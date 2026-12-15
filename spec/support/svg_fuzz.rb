# frozen_string_literal: true

require "ffi"
require "json"
require "timeout"

module SvgFuzz
  MUTATIONS = %i[truncation unclosed_tag mismatched_tag bad_entity
                 bad_encoding duplicate_attribute random_bytes huge_attribute].freeze
  FIXTURES = Dir[File.expand_path("../fixtures/profiles/*/valid/*.svg", __dir__)].freeze
  Case = Struct.new(:content, :fixture, :mutation, :index, keyword_init: true)

  # Ten levels of ten references: 30 GB of "lol" if fully expanded.
  # Returns the internal subset declarations and the body reference.
  def self.billion_laughs
    levels = (1..10).map { |i| %(<!ENTITY lol#{i} "#{"&lol#{i - 1};" * 10}">) }
    [%(<!ENTITY lol0 "lol">#{levels.join}), "&lol10;"]
  end

  # One 64 KiB entity referenced 1,000 times: 64 MiB if expanded.
  def self.quadratic_blowup
    [%(<!ENTITY big "#{'x' * 65_536}">), "&big;" * 1_000]
  end

  def self.large_attribute(attribute, size)
    element, value = case attribute
                     when "d" then ["path", "M0 0".ljust(size)]
                     when "href" then ["image", "data:text/plain,".ljust(size, "a")]
                     when "style"
                       url = "url(https://example.test)"
                       ["rect", "fill:".ljust(size - url.bytesize) + url]
                     end
    %(<svg xmlns="http://www.w3.org/2000/svg"><#{element} #{attribute}="#{value}"/></svg>)
  end

  # Both counters include native parser allocations, unlike GC.stat.
  module ResourceUsage
    extend FFI::Library

    def self.cpu_seconds
      if defined?(Process::CLOCK_PROCESS_CPUTIME_ID)
        return Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
      end

      times = Process.times
      times.utime + times.stime
    end

    if Gem.win_platform?
      ffi_lib "kernel32"
      attach_function :GetCurrentProcess, [], :pointer
      attach_function :K32GetProcessMemoryInfo, %i[pointer pointer uint32], :int

      def self.peak_bytes
        # PROCESS_MEMORY_COUNTERS starts with two DWORDs, then eight SIZE_Ts.
        size = 8 + (8 * FFI.type_size(:size_t))
        buffer = FFI::MemoryPointer.new(:char, size)
        buffer.put_uint32(0, size)
        if K32GetProcessMemoryInfo(GetCurrentProcess(), buffer, size).zero?
          raise "K32GetProcessMemoryInfo failed"
        end

        buffer.get(:size_t, 8) # PeakWorkingSetSize
      end
    else
      ffi_lib FFI::Library::LIBC
      attach_function :getrusage, %i[int pointer], :int

      def self.peak_bytes
        # Two timevals followed by fourteen longs on Linux and macOS.
        buffer = FFI::MemoryPointer.new(:long, 18)
        raise "getrusage failed" unless getrusage(0, buffer).zero?

        peak = buffer.get_long(4 * FFI.type_size(:long))
        RUBY_PLATFORM.include?("darwin") ? peak : peak * 1024
      end
    end
  end

  class WorkerError < StandardError; end

  # A parent-side watchdog also catches native hangs, aborts and stack overflows.
  # Linux additionally has an address-space ceiling; both platforms assert peak
  # resident memory for each fresh worker, including input construction.
  class Worker
    MEMORY_LIMIT = 256 * 1024 * 1024
    ADDRESS_SPACE_LIMIT = 1024 * 1024 * 1024
    TIME_LIMIT = 10

    def self.report(writer)
      result = begin
        yield
        { peak_bytes: ResourceUsage.peak_bytes }
      rescue Exception => e # rubocop:disable Lint/RescueException
        # Transport failures, including fatal Ruby errors, to the parent.
        { error: "#{e.class}: #{e.message}", backtrace: e.backtrace }
      end
      writer.write(JSON.generate(result))
      writer.close
      exit! 0
    end

    # Windows cannot fork a block. Replay the example in a fresh interpreter,
    # selecting the requested case when a seeded example runs several workers.
    def self.spawn_example(context, writer)
      Process.spawn(RbConfig.ruby, "-Ilib", "-Ispec", "-rrspec/core", "-rsupport/svg_fuzz",
                    "-e", "SvgFuzz::Worker.replay(*ARGV)", RSpec.current_example.id, context, out: writer)
    end

    def self.replay(example_id, context)
      @target = context
      RSpec::Core::Runner.run([example_id], $stderr, File.open(File::NULL, "w"))
      abort "Worker did not reach #{context}"
    end

    def self.start_worker(context, reader, writer, &block)
      return spawn_example(context, writer) unless Process.respond_to?(:fork)

      Process.fork do
        reader.close
        Process.setrlimit(:CORE, 0)
        Process.setrlimit(:AS, ADDRESS_SPACE_LIMIT) if RUBY_PLATFORM.include?("linux")
        report(writer, &block)
      end
    end

    def self.run(context, memory_limit: MEMORY_LIMIT, &block)
      if @target
        return unless @target == context

        report($stdout, &block)
      end

      reader, writer = IO.pipe
      pid = start_worker(context, reader, writer, &block)
      writer.close
      output, status = Timeout.timeout(TIME_LIMIT) do
        [reader.read, Process.waitpid2(pid).last]
      end
      pid = nil
      raise WorkerError, "#{context}: worker #{status}" unless status.success?

      report = JSON.parse(output)
      if report["error"]
        raise WorkerError, "#{context}: #{report['error']}", report["backtrace"]
      end
      if report.fetch("peak_bytes") > memory_limit
        raise WorkerError, "#{context}: peak RSS #{report['peak_bytes']} exceeds #{memory_limit} bytes"
      end

      report
    rescue Timeout::Error
      raise WorkerError, "#{context}: worker exceeded #{TIME_LIMIT} seconds"
    ensure
      reader&.close unless reader&.closed?
      writer&.close unless writer&.closed?
      if pid
        Process.kill("KILL", pid)
        Process.waitpid(pid)
      end
    end
  end

  # A local RNG and sorted corpus keep reproduction independent of RSpec's seed.
  class Generator
    def initialize(seed:)
      @random = Random.new(seed)
    end

    def each(iterations)
      return enum_for(__method__, iterations) unless block_given?

      iterations.times do |index|
        fixture = FIXTURES.sample(random: @random)
        mutation = MUTATIONS[index % MUTATIONS.length]
        content = mutate(File.read(fixture), mutation)
        yield Case.new(content: content, fixture: fixture,
                       mutation: mutation, index: index)
      end
    end

    private

    def mutate(svg, mutation)
      case mutation
      when :truncation
        svg.byteslice(0, @random.rand(svg.bytesize))
      when :unclosed_tag
        svg.sub(%r{</svg\s*>}, "")
      when :mismatched_tag
        svg.sub(%r{</svg\s*>}, "</fuzz#{@random.rand(1000)}>")
      when :bad_entity
        insert_attribute(svg, "fuzz", ["&missing;", "&#0;", "&#x110000;", "&"].sample(random: @random))
      when :bad_encoding
        insert_attribute(svg, "fuzz", ["\xFF", "\xC0\xAF", "\xED\xA0\x80"].sample(random: @random))
      when :duplicate_attribute
        svg.sub("<svg", '<svg fuzz="one" fuzz="two"')
      when :random_bytes
        bytes = @random.bytes(@random.rand(1..64))
        svg.b.insert(@random.rand(0..svg.bytesize), bytes).force_encoding("UTF-8")
      when :huge_attribute
        insert_attribute(svg, "fuzz", "x" * @random.rand(65_536..131_072))
      end
    end

    def insert_attribute(svg, name, value)
      svg.sub("<svg", "<svg #{name}=\"#{value}\"")
    end
  end
end

# frozen_string_literal: true

module SvgConform
  module CoverageMatrix
    def self.build(requirements)
      Array(requirements).to_h do |requirement|
        [requirement.id, { type: requirement.type, coverage: requirement.coverage }]
      end
    end
  end
end

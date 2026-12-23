# frozen_string_literal: true

require_relative "alhena/version"
require_relative "alhena/data_compat"

module Alhena
  class Error < StandardError; end
  class InvalidFont < Error; end
  class UnsupportedFont < Error; end
  Metrics = Struct.new(:width, :ascent, :descent, :line_gap, keyword_init: true)
end

require_relative "alhena/bitmap"
require_relative "alhena/outline"
require_relative "alhena/binary"
require_relative "alhena/rasterizer"
require_relative "alhena/cff"
require_relative "alhena/cff_subset"
require_relative "alhena/font"
require_relative "alhena/subset"
require_relative "alhena/variation"
require_relative "alhena/kerning"
require_relative "alhena/png"
require_relative "alhena/color"
require_relative "alhena/cache"

# typed: strong
# frozen_string_literal: true

# Stand-ins for the dependency constants rbi/graph_query.rbi names, so Sorbet can check graph_query's RBI on its own
# (rake rbi). Apps get the real ones from their own gem RBIs (Tapioca).
module ActiveSupport
  module Concern; end
end

module ActiveRecord
  class Base; end
  class Relation; end
end

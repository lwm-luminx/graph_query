# frozen_string_literal: true

module GraphQuery
  # One writable edge declaration. A set never guesses which table to replace in a union.
  class EdgeSet
    include Enumerable

    def initialize(graph, owner, name, via:, to:)
      @graph = graph
      @owner = owner
      @name = name.to_sym
      @via = via
      @edge = select_edge(to)
      @target = @edge.to.constantize
      raise ArgumentError, 'a persisted owner is required' unless owner.persisted?
      raise ArgumentError, 'use hash conditions for writable sets' unless @edge.conditions.all?(Hash)
    end

    def each(&) = members.each(&)
    def include?(record) = members.include?(record)
    def subset?(others) = members.subset?(targets(others))
    def proper_subset?(others) = members.proper_subset?(targets(others))
    def superset?(others) = members.superset?(targets(others))
    def proper_superset?(others) = members.proper_superset?(targets(others))
    def disjoint?(others) = members.disjoint?(targets(others))
    def intersect?(others) = members.intersect?(targets(others))
    def same_members?(others) = members == targets(others)

    def add!(record, attributes: {}) = @graph.link(@owner, @name, check(record), via: @via, attributes:)
    def remove!(record) = @graph.unlink(@owner, @name, check(record), via: @via)
    def replace!(others) = change(others) { |_, given| given }
    def union!(others) = change(others) { |current, given| current | given }
    def difference!(others) = change(others) { |current, given| current - given }
    def intersection!(others) = change(others) { |current, given| current & given }
    def symmetric_difference!(others) = change(others) { |current, given| current ^ given }
    def clear! = replace!([])

    private

    def select_edge(to)
      edges = GraphQuery.registry.walkable([@owner.class.polymorphic_name], [@name], :out).map(&:first)
      edges.reject!(&:sql)
      edges.select! { it.table_model == GraphQuery.type_name(@via) } if @via
      edges.select! { it.to == GraphQuery.type_name(to) } if to
      raise NoEdges, "no writable #{@name} edge" if edges.empty?
      raise AmbiguousResult, "ambiguous #{@name} edge, pass via: or to:" unless edges.one?

      edges.first
    end

    def members
      rows = @edge.model.where(@edge.source_column => @owner.id)
      @edge.conditions.each { rows = rows.where(it) }
      @target.where(@target.primary_key => rows.select(@edge.target_column)).to_set
    end

    def check(record)
      raise ArgumentError, "expected a persisted #{@target}" unless record.is_a?(@target) && record.persisted?

      record
    end

    def targets(others)
      raise ArgumentError, 'pass a collection of records' unless others.is_a?(Enumerable) && !others.is_a?(Hash)

      others.to_set { check(it) }
    end

    def change(others)
      @graph.lock_edges(@owner)
      current = members
      desired = yield(current, targets(others))
      if @edge.table_model == @edge.from && @edge.source_column == @owner.class.primary_key && desired.size > 1
        raise ArgumentError, 'a belongs_to edge has at most one target'
      end

      (current - desired).each { remove!(it) }
      (desired - current).each { add!(it) }
      desired.to_a
    end
  end
end

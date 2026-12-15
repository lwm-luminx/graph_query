# frozen_string_literal: true

module GraphQuery
  # A named query over a self-referential parent edge. Only GraphQuery interprets the hierarchy.
  class View
    MODES = %i[inherit collect replace own].freeze
    attr_reader :model, :name, :via, :fields, :edges, :overrides, :projection, :mode

    def initialize(model, name, via:, fields: [], edges: {}, overrides: nil, projection: nil, mode: :sync, watches: {})
      @model = model
      @name = name.to_sym
      @via = via.to_sym
      @fields = fields.map { it.to_s.dup.freeze }.freeze
      @overrides = overrides.to_s.dup.freeze if overrides
      @edges = edges.transform_keys(&:to_sym).transform_values(&:to_sym).freeze
      @projection = projection
      @mode = projection ? mode.to_sym : :live
      raise ArgumentError, 'unknown edge resolution mode' unless (@edges.values - MODES).empty?

      raise ArgumentError, 'a stored mode requires a projection' if !projection && !%i[sync live].include?(mode.to_sym)

      configure_projection(watches) unless @mode == :live
    end

    def metadata
      { name:, model: model.name, via:, fields:, overrides:, edges:, projection: projection&.name, mode:,
        sources: sources.freeze }.freeze
    end

    def sources
      return [:live] if mode == :live

      options = %i[live projected auto]
      options << :cached if mode == :on_demand
      options
    end

    def fetch(id, source: :live)
      raise ArgumentError, "unsupported source #{source.inspect} for #{name}" unless sources.include?(source)

      case source
      when :live then calculate(id)
      when :projected then stored(id)
      when :auto then stored(id) || calculate(id)
      when :cached then projection.fetch_projection!(id)&.graph_data
      end
    end

    # Retcon passes both previous and current owner keys here, including those of moved attachments.
    def dependents(ids)
      result = []
      if uses_ancestors?
        children = model.where(parent_key => ids)
        result.concat(children.traverse(via, direction: :in, depth: 0..).pluck(model.primary_key))
      end
      result.concat(model.where(model.primary_key => ids).traverse(via, depth: 1..).pluck(model.primary_key)) if
        edges.value?(:collect)
      result
    end

    private

    def uses_ancestors? = fields.any? || edges.values.intersect?(%i[inherit replace])

    def stored(id) = projection.find_by(id:)&.graph_data

    def parent_key
      candidates = GraphQuery.registry.walkable([model.polymorphic_name], [via], :out).map(&:first)
      edge = candidates.first
      unless candidates.one? && edge.to == model.polymorphic_name && edge.table_model == model.name &&
             edge.source_column == model.primary_key && edge.target_column
        raise ArgumentError, "#{via} must point to a parent on the same model through a foreign key"
      end

      edge.target_column
    end

    def dependencies(extra)
      sources = extra.to_a
      edges.each_key do |edge|
        candidates = GraphQuery.registry.walkable([model.polymorphic_name], [edge], :out)
        raise NoEdges, "unknown edge #{edge}" if candidates.empty?

        candidates.map(&:first).each do |link|
          if link.sql
            raise ArgumentError, 'computed edges need explicit watches' if extra.empty?
          elsif link.model != model || link.source_column != model.primary_key
            sources << [link.model, link.source_column]
          end
        end
      end
      sources.uniq
    end

    def configure_projection(extra)
      require 'retcon'
      existing = projection.projection_definition if projection < Retcon::Projection::Model
      if mode == :existing
        raise ArgumentError, 'expected an existing Retcon projection keyed by id' unless existing&.key_columns == ['id']
        raise ArgumentError, 'configure watches on the existing projection' unless extra.empty?

        @mode = existing.mode
        return
      end
      raise ArgumentError, 'projection already configured, use mode: :existing' if existing

      install_projection(extra)
    end

    def install_projection(extra)
      dependencies = dependencies(extra)
      unless [model, *dependencies.map(&:first)].all? { |source| source < Retcon::Model }
        raise ArgumentError, 'projection sources must be versioned'
      end

      parent = parent_key if edges.value?(:collect)
      view = self
      owner = model
      projection.include(Retcon::Projection::Model) unless projection < Retcon::Projection::Model
      projection.projection(mode:, key: :id, backup: false) do
        watches owner, key: owner.primary_key
        watches owner, key: parent if parent
        dependencies.each { |klass, column| watches klass, key: column }
        expand_keys { |ids| view.dependents(ids) }
        scopes { owner.pluck(owner.primary_key) }
        compute do |id|
          data = view.fetch(id)
          { graph_data: data } if data
        end
      end
    end

    def calculate(id)
      node = model.find_by(model.primary_key => id)
      return unless node

      chain = uses_ancestors? ? lineage(node) : [node]
      values, origins = compose(chain)
      links = edges.to_h { |edge, policy| [edge.to_s, resolve(edge, policy, node, chain)] }
      { 'fields' => values, 'sources' => origins, 'edges' => links }.as_json
    end

    def lineage(node)
      key = parent_key
      nodes = node.traverse(via, depth: 0..).to_relation(model).index_by(&:id)
      seen = Set.new
      chain = []
      while node
        raise Error, "cycle in #{via}" unless seen.add?(node.id)

        chain << node
        node = nodes[node[key]]
      end
      chain
    end

    def compose(chain)
      values = {}
      origins = {}
      fields.each do |field|
        source = chain.find { |row| !row[field].nil? || (overrides && Array(row[overrides]).include?(field)) }
        values[field] = source&.[](field)
        origins[field] = source&.id
      end
      [values, origins]
    end

    def resolve(edge, policy, node, chain)
      pairs = case policy
              when :own then node.traverse(edge).pairs
              when :inherit then model.where(model.primary_key => chain.map(&:id)).traverse(edge).pairs
              when :collect then node.traverse(via, direction: :in, depth: 0..).traverse(edge).pairs
              when :replace then chain.lazy.map { |row| row.traverse(edge).pairs }.find(&:any?) || []
              end
      pairs.sort
    end
  end
end

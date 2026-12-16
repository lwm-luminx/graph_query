# frozen_string_literal: true

module GraphQuery
  # A named query over a parent or template edge. Only GraphQuery interprets the hierarchy.
  class View
    MODES = %i[inherit collect replace own].freeze
    attr_reader :model, :name, :via, :fields, :edges, :overrides, :projection, :mode, :template, :materialized

    def initialize(model, name, via:, fields: [], edges: {}, overrides: nil, template: nil, materialized: false,
                   **storage)
      @template = template
      @materialized = materialized
      @model = model
      @name = name.to_sym
      @via = via.to_sym
      @fields = fields.map { it.to_s.dup.freeze }.freeze
      @overrides = overrides.to_s.dup.freeze if overrides
      @edges = edges.transform_keys(&:to_sym).transform_values(&:to_sym).freeze
      raise ArgumentError, 'materialized views need overrides' if materialized && !overrides
      raise ArgumentError, 'collection requires a self edge' if template && @edges.value?(:collect)

      configure_storage(**storage)
    end

    def configure_storage(projection: nil, mode: :sync, watches: {})
      @projection = projection
      @mode = projection ? mode.to_sym : :live
      raise ArgumentError, 'unknown edge resolution mode' unless (@edges.values - MODES).empty?

      raise ArgumentError, 'a stored mode requires a projection' if !projection && !%i[sync live].include?(mode.to_sym)

      configure_projection(watches) unless @mode == :live
    end

    private :configure_storage

    def metadata
      { name:, model: model.name, via:, template: template&.name, materialized:, fields:, overrides:, edges:,
        projection: projection&.name, mode:, sources: sources.freeze }.freeze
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

    # Schedulers already have the template and may be composing an unsaved occurrence.
    # Keep native Ruby types here. Stored graph data is serialized only at the read boundary.
    def attributes_for(record, base)
      raise ArgumentError, 'wrong record or template' unless record.is_a?(model) && base.is_a?(template || model)
      raise ArgumentError, 'template does not match foreign key' unless base.persisted? && record[parent_key] == base.id

      compose([record, base]).first
    end

    # Retcon passes both previous and current owner keys here, including those of moved attachments.
    def dependents(ids)
      return [] if template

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
      unless candidates.one? && edge.to == (template || model).polymorphic_name && edge.table_model == model.name &&
             edge.source_column == model.primary_key && edge.target_column && edge.conditions.empty?
        raise ArgumentError, "#{via} must point to a parent through a foreign key"
      end

      edge.target_column
    end

    def dependencies(extra, owner)
      sources = extra.to_a
      edges.each do |edge, policy|
        next if owner != model && policy == :own

        candidates = GraphQuery.registry.walkable([owner.polymorphic_name], [edge], :out)
        raise NoEdges, "unknown edge #{edge}" if candidates.empty?

        candidates.map(&:first).each do |link|
          if link.sql
            raise ArgumentError, 'computed edges need explicit watches' if extra.empty?
          elsif link.model != owner || link.source_column != owner.primary_key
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

    def template_dependencies
      return [] unless template

      [[template, template.primary_key], *dependencies({}, template)]
    end

    def template_ids(ids) = model.where(parent_key => ids).pluck(model.primary_key)

    def install_projection(extra)
      direct = dependencies(extra, model)
      inherited = template_dependencies
      validate_sources(direct + inherited)
      register_projection(direct, inherited)
    end

    def validate_sources(links)
      return if [model, *links.map(&:first)].all? { |source| source < Retcon::Model }

      raise ArgumentError, 'projection sources must be versioned'
    end

    def register_projection(direct, inherited)
      parent = parent_key if edges.value?(:collect)
      view = self
      owner = model
      projection.include(Retcon::Projection::Model) unless projection < Retcon::Projection::Model
      projection.projection(mode:, key: :id, backup: false) do
        watches owner, key: owner.primary_key
        watches owner, key: parent if parent
        direct.each { |klass, column| watches klass, key: column }
        inherited.each { |klass, column| watches klass, key: column, map_keys: view.method(:template_ids) }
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
      return [node, template.find_by(template.primary_key => node[key])].compact if template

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
        source = chain.find { |row| owns?(row, field, chain.last) || (!materialized && !row[field].nil?) }
        values[field] = source&.[](field)
        origins[field] = source&.id
      end
      [values, origins]
    end

    def owns?(row, key, base)
      return true if materialized && row.equal?(base)

      overrides && row.is_a?(model) && Array(row.public_send(overrides)).include?(key.to_s)
    end

    def replacement(chain, edge)
      chain.each do |row|
        return row.traverse(edge).pairs if owns?(row, edge, chain.last)
        next if materialized

        pairs = row.traverse(edge).pairs
        return pairs if pairs.any?
      end
      []
    end

    def resolve(edge, policy, node, chain)
      pairs = case policy
              when :own then node.traverse(edge).pairs
              when :inherit then GraphQuery.from_pairs(chain.map { [it.class, it.id] }).traverse(edge).pairs
              when :collect then node.traverse(via, direction: :in, depth: 0..).traverse(edge).pairs
              when :replace then replacement(chain, edge)
              end
      pairs.sort
    end
  end
end

# typed: strict
# frozen_string_literal: true

# Type-check calls against the shipped declarations without loading the implementation.
class GraphQueryExample < ActiveRecord::Base
  extend T::Sig
  include GraphQuery::Model

  sig { params(template: ActiveRecord::Base, member: ActiveRecord::Base).returns(T::Boolean) }
  def only_host?(template, member)
    view = self.class.graph_view(:listing, via: :series, template: ActiveRecord::Base,
                                           overrides: :owned_fields, materialized: true)
    view.attributes_for(self, template)
    graph_view(:listing, source: :live)
    graph_action(:schedule, actor: member, date: '2026-12-15')
    graph = GraphQuery.transaction do |tx|
      tx.add_edge(self, :host, member)
      tx.remove_edge(self, :host, member)
      tx.set_edges(self, :host, [member], via: :Credit)
      tx.edge_set(self, :host).union!([member])
    end
    graph.edge_set(self, :host).subset?([member])
  end
end

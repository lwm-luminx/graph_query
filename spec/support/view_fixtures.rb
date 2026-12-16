# frozen_string_literal: true

require 'retcon'

class GqViewSchema < ActiveRecord::Migration[7.1]
  include Retcon::Schema

  def change
    create_retcon_tables
    create_retcon_projections
    create_table(:gq_templates) { |t| t.string :title }
    version_table :gq_templates
    create_table :gq_nodes do |t|
      t.string :title
      t.boolean :active
      t.bigint :parent_id
      t.bigint :template_id
      t.string :overrides, array: true, default: []
    end
    create_table :gq_assignments do |t|
      t.bigint :node_id
      t.bigint :template_id
      t.bigint :target_id
    end
    version_table :gq_nodes
    version_table :gq_assignments
    create_retcon_projection(:gq_cards) { |t| t.jsonb :graph_data }
  end
end

class GqAssignment < ActiveRecord::Base
  include Retcon::Model
end

class GqCard < ActiveRecord::Base; end

class GqTemplate < ActiveRecord::Base
  include Retcon::Model

  graph_edge :venues, through: GqAssignment, source: :template_id, target: :target_id, to: 'GqNode'
end

class GqNode < ActiveRecord::Base
  include Retcon::Model

  belongs_to :template, class_name: 'GqTemplate', optional: true
  graph_edge :template, association: :template
  belongs_to :parent, class_name: 'GqNode', optional: true
  graph_edge :base, association: :parent
  graph_edge :venues, through: GqAssignment, source: :node_id, target: :target_id, to: GqNode
end

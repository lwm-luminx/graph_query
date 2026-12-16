# frozen_string_literal: true

require_relative 'spec_helper'
require_relative 'support/view_fixtures'

RSpec.describe GraphQuery::View do
  let(:parent) { GqNode.create!(title: 'Base', active: true) }
  let(:child) { GqNode.create!(parent:, active: false) }
  let(:leaf) { GqNode.create!(parent: child) }

  around do |example|
    ActiveRecord::Migration.suppress_messages { GqViewSchema.new.migrate(:up) }
    Retcon.as(Retcon::Actor.system) { example.run }
  end

  after do
    GqNode.graph_views.clear
    GqCard.projection_definition = nil if GqCard < Retcon::Projection::Model
    Retcon::Projection.models.delete('GqCard')
  end

  def declare(mode = :on_demand, policy = :inherit)
    GqNode.graph_view :card, via: :base, fields: %i[title active], overrides: :overrides,
                             edges: { venues: policy }, projection: GqCard, mode:
  end

  def read(node, source = :live) = node.graph_view(:card, source:)

  it 'can deploy a view on unversioned models before enabling projection storage' do
    place = GqPlace.create!(name: 'Local')
    view = GqPlace.graph_view :preview, via: :within, fields: [:name], projection: GqCard, mode: 'live'
    expect(view.metadata).to include(mode: :live, sources: [:live], projection: 'GqCard')
    expect(Retcon::Projection.models).not_to have_key('GqCard')
    expect(place.graph_view(:preview)['fields']).to eq('name' => 'Local')
    expect { place.graph_view(:preview, source: :cached) }.to raise_error(ArgumentError)
  ensure
    GqPlace.graph_views.delete(:preview)
  end

  it 'composes individual fields, including false and explicit clears, with their sources' do
    view = GqNode.graph_view :card, via: :base, fields: %i[title active], overrides: :overrides
    expect(view.metadata).to include(sources: [:live], via: :base)
    expect(read(leaf)['fields']).to eq('title' => 'Base', 'active' => false)
    expect(read(leaf)['sources']).to eq('title' => parent.id, 'active' => child.id)
    child.update!(overrides: ['title'])
    expect(read(leaf)['fields']['title']).to be_nil
    expect { read(child, :cached) }.to raise_error(ArgumentError)
  end

  it 'caches on demand, invalidates descendants and leaves unrelated cached rows alone' do
    declare
    expect(read(leaf, :projected)).to be_nil
    expect(read(leaf, :auto)).to eq(read(leaf))
    expect(GqCard.count).to eq(0)
    expect(read(leaf, :cached)).to eq(read(leaf))
    other = GqNode.create!(title: 'Other')
    read(other, :cached)
    parent.update!(title: 'Changed')
    expect(GqCard.pluck(:id)).to eq([other.id])
    expect(read(leaf, :cached)['fields']['title']).to eq('Changed')
    expect(read(leaf, :projected)).to eq(read(leaf))
  end

  it 'deduplicates inherited edges and invalidates former and new owners on a move' do
    declare
    other = GqNode.create!
    link = GqAssignment.create!(node_id: parent.id, target_id: other.id)
    GqAssignment.create!(node_id: child.id, target_id: other.id)
    expect(read(leaf, :cached)['edges']['venues']).to eq([['GqNode', other.id]])
    read(other, :cached)
    link.update!(node_id: other.id)
    expect(GqCard.count).to eq(0)
    expect(read(other, :cached)['edges']['venues']).to eq([['GqNode', other.id]])
  end

  it 'collects descendant edges upward and updates both branches after reparenting' do
    declare(:sync, :collect)
    other = GqNode.create!
    GqAssignment.create!(node_id: leaf.id, target_id: other.id)
    expect(read(parent, :projected)['edges']['venues']).to eq([['GqNode', other.id]])
    child.update!(parent: other)
    expect(read(parent, :projected)['edges']['venues']).to be_empty
    expect(read(other, :projected)).to eq(read(other))
    expect(GqCard.verify).to be_empty
  end

  it 'can read an already configured Retcon projection without replacing its computation' do
    declare(:sync)
    definition = GqCard.projection_definition
    GqNode.graph_view :other, via: :base, projection: GqCard, mode: :existing
    expect(child.graph_view(:other, source: :projected)).to eq(read(child))
    expect(GqCard.projection_definition).to equal(definition)
    expect { declare }.to raise_error(ArgumentError, /already configured/)
  end

  it 'reads a deferred snapshot until Retcon catches up' do
    declare(:deferred)
    expect(read(child, :projected)).to be_nil
    GqCard.catch_up!
    parent.update!(title: 'New')
    expect(read(child, :projected)['fields']['title']).to eq('Base')
    expect(read(child)['fields']['title']).to eq('New')
    GqCard.catch_up!
    expect(read(child, :projected)).to eq(read(child))
  end

  it 'distinguishes local membership from the nearest populated set' do
    GqNode.graph_view :card, via: :base, edges: { venues: :replace }
    GqNode.graph_view :direct, via: :base, edges: { venues: :own }
    GqAssignment.create!(node_id: parent.id, target_id: parent.id)
    GqAssignment.create!(node_id: child.id, target_id: child.id)
    expect(read(leaf)['edges']['venues']).to eq([['GqNode', child.id]])
    expect(leaf.graph_view(:direct)['edges']['venues']).to be_empty
  end

  it 'rejects a cycle and avoids filling a partial result' do
    declare
    parent.update!(parent: child)
    expect { read(child, :cached) }.to raise_error(GraphQuery::Error, /cycle/)
    expect(read(child, :projected)).to be_nil
  end

  it 'preserves cached rows across rolled-back changes and evicts deleted records' do
    declare
    prior = read(child, :cached)
    GqNode.transaction(requires_new: true) do
      parent.update!(title: 'Temporary')
      expect(read(child, :projected)).to be_nil
      raise ActiveRecord::Rollback
    end
    expect(read(child, :projected)).to eq(prior)
    child.destroy!
    expect(read(child, :cached)).to be_nil
  end

  def template_view
    GqNode.graph_view :card, via: :template, template: GqTemplate, materialized: true, fields: [:title],
                             overrides: :overrides, edges: { venues: :replace }, projection: GqCard, mode: :on_demand
  end

  it 'ignores stale materialized values and retains empty overrides' do
    base = GqTemplate.create!(title: 'Weekly')
    parent.update!(template: base)
    GqAssignment.create!(template_id: base.id, target_id: child.id)
    expect(template_view.attributes_for(parent, base)).to eq('title' => 'Weekly')
    expect(read(parent, :cached)['edges']['venues']).to eq([['GqNode', child.id]])
    base.update!(title: 'Moved')
    expect(read(parent, :projected)).to be_nil
    expect(read(parent, :cached)['fields']['title']).to eq('Moved')
    parent.update!(overrides: %w[title venues], title: nil)
    expect(read(parent, :cached)['fields']['title']).to be_nil
    expect(read(parent, :cached)['edges']['venues']).to be_empty
  end

  it 'evicts dates of both templates when an inherited relationship moves' do
    template_view
    parent.update!(template: GqTemplate.create!)
    child.update!(template: GqTemplate.create!)
    link = GqAssignment.create!(template_id: parent.template_id, target_id: child.id)
    [parent, child, leaf].each { read(it, :cached) }
    link.update!(template_id: child.template_id)
    expect(GqCard.pluck(:id)).to eq([leaf.id])
    expect(read(child, :cached)['edges']['venues']).to eq([['GqNode', child.id]])
  end
end

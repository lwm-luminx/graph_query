# frozen_string_literal: true

require_relative 'spec_helper'

RSpec.describe GraphQuery::EdgeSet do
  let(:owner) { GqPlace.create!(name: 'City') }
  let(:one) { GqVenue.create!(name: 'First') }
  let(:two) { GqVenue.create!(name: 'Second') }

  it 'records exactly the membership delta and leaves retained links alone' do
    tx = GraphQuery.transaction do |g|
      g.add_edge(owner, :has_venue, one)
      g.set_edges(owner, :has_venue, [one, two, two])
      g.edge_set(owner, :has_venue).difference!([one])
    end
    expect(tx.changes.map(&:action)).to eq(%i[link link unlink])
    expect(owner.gq_venues.reload).to eq([two])
  end

  it 'supports set predicates, symmetric differences and empty replacement' do
    GraphQuery.transaction do |g|
      edges = g.edge_set(owner, :has_venue)
      edges.union!([one, two])
      edges.intersection!([one])
      expect(edges).to be_proper_subset([one, two])
      expect(edges).to be_disjoint([two])
      edges.symmetric_difference!([one, two])
      expect(edges).to be_same_members([two])
      edges.clear!
      expect(edges.to_a).to be_empty
    end
  end

  it 'scopes through writes and rolls back the whole set on invalid input' do
    child = GqPlace.create!(name: 'Small')
    expect do
      GraphQuery.transaction do |g|
        g.set_edges(owner, :contains, [child], via: GqGrouping)
        g.set_edges(owner, :contains, [two], via: GqGrouping)
      end
    end.to raise_error(ArgumentError)
    expect(GqGrouping.count).to eq(0)
  end
end

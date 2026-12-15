# frozen_string_literal: true

require_relative 'spec_helper'
require 'graph_query/graphql'

class GqCommand < ActiveRecord::Base
  self.table_name = 'gq_places'

  class PublishJob
    def self.perform_later(record, name, actor, inputs); end
  end

  POLICY = ->(actor, record, **) { actor == :editor && record.kind != 'locked' }

  def rename(title:, actor:, graph:, fail_after: false)
    raise unless actor == :editor && graph.is_a?(GraphQuery::Transaction)

    update!(name: title)
    raise GraphQuery::Error, 'aborted' if fail_after

    name
  end

  graph_action :rename, arguments: { title: String, fail_after: :boolean }, returns: String, authorize: POLICY

  def publish(title:) = update!(name: title)
end

RSpec.describe GraphQuery::Action do
  let(:row) { GqCommand.create!(name: 'Before') }
  let(:job) { class_double(GqCommand::PublishJob, perform_later: 'queued') }

  before do
    GqCommand.graph_action :publish, mode: :async, job:, arguments: { title: String },
                                     authorize: GqCommand::POLICY
  end

  after { GqCommand.graph_actions.delete(:publish) }

  it 'describes caller inputs separately from injected context' do
    expect(GqCommand.graph_actions.fetch(:rename).metadata)
      .to include(mode: :sync, arguments: { title: String, fail_after: :boolean }, required: [:title], returns: String)
    expect(row.graph_action(:rename, actor: :editor, title: 'After')).to eq('After')
    expect(row.reload.name).to eq('After')
  end

  it 'rolls back writes on failure' do
    expect { row.graph_action(:rename, actor: :editor, title: 'After', fail_after: true) }
      .to raise_error(GraphQuery::Error, 'aborted')
    expect(row.reload.name).to eq('Before')
  end

  it 'runs only registered actions with the declared inputs' do
    expect { row.graph_action(:destroy!, actor: :editor) }.to raise_error(KeyError)
    expect { row.graph_action(:publish, actor: :editor) }.to raise_error(ArgumentError)
    expect { row.graph_action(:publish, actor: :editor, title: 'X', graph: nil) }.to raise_error(ArgumentError)
    expect { row.graph_action(:publish, actor: nil, title: 'X') }.to raise_error(GraphQuery::Error, 'action denied')
    expect(job).not_to have_received(:perform_later)
  end

  it 'queues once and checks current permissions again in the worker' do
    expect(row.graph_action(:publish, actor: :editor, title: 'After')).to eq('queued')
    expect(row.reload.name).to eq('Before')
    GqCommand.where(id: row.id).update_all(kind: 'locked')
    expect { row.perform_graph_action('publish', actor: :editor, title: 'After') }
      .to raise_error(GraphQuery::Error, 'action denied')
    row.reload.update!(kind: nil)
    row.perform_graph_action('publish', actor: :editor, title: 'After')
    expect(row.reload.name).to eq('After')
    expect(job).to have_received(:perform_later).with(row, 'publish', :editor, { title: 'After' }).once
  end

  it 'rejects invalid declarations and failed enqueues' do
    expect { GqCommand.graph_action :publish, mode: :async, authorize: GqCommand::POLICY }
      .to raise_error(ArgumentError, /job/)
    allow(job).to receive(:perform_later).and_return(false)
    expect { row.graph_action(:publish, actor: :editor, title: 'After') }
      .to raise_error(GraphQuery::Error, /queued/)
  end

  describe 'GraphQL opt-in' do
    let(:schema) do
      root = Class.new(GraphQL::Schema::Object) do
        graphql_name 'Actions'
        extend GraphQuery::GraphQL::MutationFields

        graph_actions GqCommand
      end
      Class.new(GraphQL::Schema) { mutation(root) }
    end

    def execute(action, actor)
      query = %(mutation { gqCommand#{action}(input: {id: "#{row.id}", title: "After"}) { result errors } })
      schema.execute(query, context: { current_user: actor }).to_h.fetch('data').values.first
    end

    it 'uses the authenticated actor and returns a value or queue acknowledgement' do
      expect(execute('Rename', nil)['errors']).to eq(['action denied'])
      expect(execute('Publish', :editor)).to eq('result' => true, 'errors' => [])
      expect(row.reload.name).to eq('Before')
      expect(execute('Rename', :editor)).to eq('result' => 'After', 'errors' => [])
    end
  end
end

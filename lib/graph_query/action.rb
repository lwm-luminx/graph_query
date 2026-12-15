# frozen_string_literal: true

module GraphQuery
  # An explicitly exposed model command. The host supplies authorization and its job adapter.
  class Action < Mutation
    attr_reader :mode

    def initialize(authorize:, mode: :sync, job: nil, arguments: {}, returns: nil, description: nil, **)
      super(**, arguments:, returns:, description:)
      @mode = mode.to_sym
      @job = job
      @authorize = authorize
      validate!
    end

    def keywords = super - [:actor]
    def required = super - [:actor]
    def async? = mode == :async

    def metadata
      { model: model.name, name:, mode:, arguments: arguments.dup.freeze, required: required.freeze,
        returns: returns || model, description: }.freeze
    end

    def call(record, actor:, **inputs)
      return execute(record, actor, inputs) unless async?

      raise ArgumentError, 'async actions need a persisted record' unless record.persisted?

      check!(record, actor, inputs)
      queued = @job.perform_later(record, name.to_s, actor, inputs)
      raise Error, 'action could not be queued' unless queued

      queued
    end

    # Called by a trusted worker after deserialization. Never enqueue again.
    def perform(record, actor:, **inputs)
      raise ArgumentError, 'expected an async action' unless async?

      raise ArgumentError, 'wrong action receiver' unless record.is_a?(model)

      execute(model.find(record.id), actor, inputs)
    end

    private

    def validate!
      raise ArgumentError, 'expected :sync or :async' unless %i[sync async].include?(mode)
      raise ArgumentError, 'authorize must be callable' unless @authorize.respond_to?(:call)
      raise ArgumentError, 'async actions need a job with perform_later' if async? && !@job.respond_to?(:perform_later)
      raise ArgumentError, 'only async actions take a job' if !async? && @job
      raise ArgumentError, 'arguments must match method keywords' unless keywords.sort == arguments.keys.sort
      raise ArgumentError, 'actions take named keyword arguments' if parameters.any? do |kind, _|
        !%i[key keyreq block].include?(kind)
      end
    end

    def check!(record, actor, inputs)
      raise ArgumentError, 'wrong action receiver' unless record.is_a?(model)
      raise ArgumentError, 'unknown action arguments' unless (inputs.keys - keywords).empty?
      raise ArgumentError, 'missing action arguments' unless (required - inputs.keys).empty?
      raise Error, 'action denied' unless @authorize.call(actor, record, **inputs)
    end

    def execute(record, actor, inputs)
      result = nil
      GraphQuery.transaction do |graph|
        check!(record, actor, inputs)
        kwargs = inputs.dup
        kwargs[:actor] = actor if parameters.any? { |_, key| key == :actor }
        kwargs[:graph] = graph if takes_graph?
        result = record.public_send(name, **kwargs)
      end
      result
    end
  end
end

# © 2026 aiaiaiai · aiaiaiai.org
# frozen_string_literal: true

# The shape of `spec.jobs` in a workload contract and the command line a request turns into.
# validate-contracts.rb refuses a contract that breaks it; plan-jobs.rb skips such a job, so a
# request can only ever run a command the reviewed contract spells out. See docs/producer-jobs.md.
module ProducerJobs
  NAME = /\A[a-z0-9][a-z0-9-]{0,39}\z/
  ARGUMENT = /\A[a-z][a-z0-9-]{0,39}\z/
  # Command words and argument values are plain words: no spaces, quotes or shell syntax, so the
  # command line needs no quoting on the server. A value never starts with "-".
  WORD = %r{\A[A-Za-z0-9_.:/=-]{1,128}\z}
  VALUE = /\A[A-Za-z0-9_.:][A-Za-z0-9_.:-]{0,63}\z/
  REPOSITORY = %r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z}
  MAX_INPUT_BYTES = 32 * 1024
  KEYS = %w[command arguments input requesters].freeze

  module_function

  # Problems with one job's declaration, empty when it is well formed.
  def errors(name, job)
    return ["job name #{name.inspect} must match #{NAME.source}"] unless name.is_a?(String) && name.match?(NAME)
    return ["jobs.#{name} must be a mapping"] unless job.is_a?(Hash)

    unknown = job.keys - KEYS
    return ["jobs.#{name}: unknown keys #{unknown.join(', ')}"] unless unknown.empty?

    command_errors(name, job["command"]) + argument_errors(name, job["arguments"]) +
      input_errors(name, job["input"]) + requester_errors(name, job["requesters"])
  end

  def command_errors(name, command)
    return ["jobs.#{name}.command must be a non-empty list of words"] unless command.is_a?(Array) && !command.empty?
    return ["jobs.#{name}.command words must match #{WORD.source}"] unless command.all? { |w| w.is_a?(String) && w.match?(WORD) }
    return ["jobs.#{name}.command must start with a program, not an option"] if command.first.start_with?("-")

    []
  end

  def argument_errors(name, arguments)
    return [] if arguments.nil?
    return ["jobs.#{name}.arguments must be a non-empty mapping"] unless arguments.is_a?(Hash) && !arguments.empty?

    arguments.flat_map do |argument, values|
      next ["jobs.#{name}.arguments name #{argument.inspect} must match #{ARGUMENT.source}"] unless argument.is_a?(String) && argument.match?(ARGUMENT)
      next ["jobs.#{name}.arguments.#{argument} must be a non-empty list of distinct values"] unless
        values.is_a?(Array) && !values.empty? && values.uniq.length == values.length
      next ["jobs.#{name}.arguments.#{argument} values must match #{VALUE.source}"] unless values.all? { |v| v.is_a?(String) && v.match?(VALUE) }

      []
    end
  end

  def input_errors(name, input)
    return [] if input.nil?
    return ["jobs.#{name}.input must be {maxBytes: N}"] unless input.is_a?(Hash) && input.keys == ["maxBytes"]

    bytes = input["maxBytes"]
    return ["jobs.#{name}.input.maxBytes must be 1-#{MAX_INPUT_BYTES}"] unless bytes.is_a?(Integer) && bytes.between?(1, MAX_INPUT_BYTES)

    []
  end

  def requester_errors(name, requesters)
    return ["jobs.#{name}.requesters must be a non-empty list of distinct owner/repo"] unless
      requesters.is_a?(Array) && !requesters.empty? && requesters.uniq.length == requesters.length
    return ["jobs.#{name}.requesters must be owner/repo"] unless requesters.all? { |r| r.is_a?(String) && r.match?(REPOSITORY) }

    []
  end

  # The words to run for a request's arguments, or nil when the arguments are not exactly the
  # declared ones with allowed values. Each declared argument is required and becomes `--name value`.
  def argv(job, arguments)
    declared = job["arguments"] || {}
    arguments = {} if arguments.nil? && declared.empty?
    return nil unless arguments.is_a?(Hash) && arguments.keys.sort == declared.keys.sort
    return nil unless arguments.all? { |argument, value| declared.fetch(argument).include?(value) }

    job["command"] + declared.keys.flat_map { |argument| ["--#{argument}", arguments.fetch(argument)] }
  end

  # Whether a request's input fits the declaration: absent when none is declared, otherwise a
  # UTF-8 string within maxBytes.
  def input_fits?(job, input)
    limit = job.dig("input", "maxBytes")
    return input.nil? if limit.nil?

    input.is_a?(String) && input.valid_encoding? && !input.empty? && input.bytesize <= limit
  end
end

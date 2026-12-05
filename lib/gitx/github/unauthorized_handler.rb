require 'delegate'
require 'octokit'
require 'thor'

module Gitx
  module Github
    # Wraps an Octokit client so a rejected token produces actionable guidance
    # instead of a stack trace, letting the caller discard the stale credential.
    class UnauthorizedHandler < SimpleDelegator
      MESSAGE = <<-MESSAGE.dedent.freeze
        GitHub rejected the authorization token (expired or revoked).
        Any cached token has been removed; rerun the command to enter a new one,
        or update GITX_GITHUB_TOKEN / run `gh auth login` if you use those instead.
      MESSAGE

      def initialize(client, &on_unauthorized)
        super(client)
        @on_unauthorized = on_unauthorized
      end

      def method_missing(name, *args, **kwargs, &block)
        super
      rescue Octokit::Unauthorized
        @on_unauthorized.call
        raise Thor::Error, MESSAGE
      end

      def respond_to_missing?(name, include_private = false)
        super
      end
    end
  end
end

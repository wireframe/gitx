require 'octokit'
require 'fileutils'
require 'yaml'
require 'open3'
require 'gitx/github/unauthorized_handler'

module Gitx
  module Github
    GLOBAL_CONFIG_FILE = '~/.config/gitx/github.yml'.freeze
    REVIEW_CONTEXT = 'peer_review'.freeze
    CLIENT_URL = 'https://github.com/wireframe/gitx'.freeze
    AUTHENTICATION_DOCS_URL = "#{CLIENT_URL}#authentication".freeze
    PULL_REQUEST_FOOTER = <<-MESSAGE.dedent
      # Pull Request Protips(tm):
      # * Describe how this change accomplishes the task at hand
      # * Use GitHub flavored Markdown http://github.github.com/github-flavored-markdown/
      # * Include links to relevent resources and related tickets
      # * Attach build artifacts, images, screenshots, screencasts, etc
      # * Review CONTRIBUTING.md for relevant workflow requirements
      #
      # This footer will automatically be stripped from the pull request description
    MESSAGE
    PULL_REQEST_TEMPLATE_FILE='.github/PULL_REQUEST_TEMPLATE.md'

    def find_or_create_pull_request(branch)
      pull_request = find_pull_request(branch)
      pull_request ||= begin
        checkout_branch(branch)
        run_git_cmd 'update'
        pull_request = create_pull_request(branch)
        say 'Created pull request: '
        say pull_request.html_url, :green

        pull_request
      end
      pull_request
    end

    # @return [Sawyer::Resource] data structure of pull request info if found
    # @return nil if no pull request found
    def find_pull_request(branch)
      head_reference = "#{github_organization}:#{branch}"
      params = {
        head: head_reference,
        state: 'open'
      }
      pull_requests = github_client.pull_requests(github_slug, params)
      pull_requests.first
    end

    # Get the current commit status of a branch
    # @see https://developer.github.com/v3/repos/statuses/#get-the-combined-status-for-a-specific-ref
    def branch_status(branch)
      response = github_client.status(github_slug, branch)
      response.state
    end

    # Update build status with peer review status
    def update_review_status(pull_request, state, description)
      commit_sha = pull_request.head.sha
      github_client.create_status(github_slug, commit_sha, state, context: REVIEW_CONTEXT, description: description)
    end

    def label_pull_request(pull_request, label)
      github_client.add_labels_to_an_issue(github_slug, pull_request.number, [label])
    end

    # @see http://developer.github.com/v3/pulls/
    def create_pull_request(branch)
      say 'Creating pull request for '
      say "#{branch} ", :green
      say 'against '
      say "#{config.base_branch} ", :green
      say 'in '
      say github_slug, :green

      title = pull_request_title(branch)
      body = pull_request_body(branch)
      github_client.create_pull_request(github_slug, config.base_branch, branch, title, body)
    end

    def pull_request_body(branch)
      changelog = run_git_cmd('log', "origin/#{config.base_branch}...#{branch}", '--reverse', '--no-merges', '--pretty=format:* %B')
      description = options[:description]

      description_template = []
      description_template << "#{description}\n" if description
      description_template << changelog
      description_template << "#{pull_request_template}\n" if pull_request_template

      ask_editor(description_template.join("\n"), editor: repo.config['core.editor'], footer: PULL_REQUEST_FOOTER)
    end

    def pull_request_title(branch)
      options[:title] || branch.gsub(/[-_]/, ' ')
    end

    def pull_request_template_file
      File.expand_path(PULL_REQEST_TEMPLATE_FILE)
    end

    def pull_request_template
      @pull_request_template ||= File.exist?(pull_request_template_file) ? File.read(pull_request_template_file) : nil
    end

    # authorization token used for github API calls
    # resolved from GITX_GITHUB_TOKEN, the gh CLI, or a token cached in the global config
    # (prompting for and caching a new token when none is found)
    # @see #{AUTHENTICATION_DOCS_URL}
    def authorization_token
      ENV['GITX_GITHUB_TOKEN'] || gh_cli_token || global_config['token'] || prompt_for_token
    end

    # @return [String] token from an authenticated gh CLI session
    # @return nil if gh is not installed or not logged in
    def gh_cli_token
      token, status = Open3.capture2('gh', 'auth', 'token', err: File::NULL)
      status.success? ? token.strip : nil
    rescue Errno::ENOENT
      nil
    end

    def prompt_for_token
      new_token = fetch_token
      save_global_config('token' => new_token)
      new_token
    end

    def fetch_token
      ask_without_echo("Github personal access token for #{username} (see #{AUTHENTICATION_DOCS_URL}): ")
    end

    def github_client_name
      timestamp = Time.now.utc.strftime('%FT%R:%S%z')
      "Git eXtensions #{timestamp}"
    end

    def github_client
      @github_client ||= UnauthorizedHandler.new(Octokit::Client.new(access_token: authorization_token)) do
        forget_cached_token
      end
    end

    def forget_cached_token
      @global_config = global_config.except('token')
      write_global_config
    end

    # @return [String] github username (ex: 'wireframe') of the current github.user
    # @raise error if github.user is not configured
    def username
      username = repo.config['github.user']
      raise "Github user not configured.  Run: `git config --global github.user 'me@email.com'`" unless username

      username
    end

    # @return the github slug for the current repository's remote origin url.
    # @example
    #   git@github.com:socialcast/wireframe/gitx.git #=> wireframe/gitx
    # @example
    #   https://github.com/wireframe/gitx.git #=> wireframe/gitx
    def github_slug
      remote = repo.config['remote.origin.url']
      remote.to_s.gsub(/\.git$/, '').split(%r{[:/]}).last(2).join('/')
    end

    def github_organization
      github_slug.split('/').first
    end

    def global_config_file
      File.expand_path(GLOBAL_CONFIG_FILE)
    end

    def global_config
      @global_config ||= File.exist?(global_config_file) ? YAML.load_file(global_config_file) : {}
    end

    def save_global_config(options)
      @global_config = global_config.merge(options)
      write_global_config
    end

    def write_global_config
      config_dir = File.dirname(global_config_file)
      ::FileUtils.mkdir_p(config_dir, mode: 0o700) unless File.exist?(config_dir)

      File.open(global_config_file, 'a+') do |file|
        file.truncate(0)
        file.write(@global_config.to_yaml)
      end
      File.chmod(0o600, global_config_file)
    end

    def ask_without_echo(message)
      value = ask(message, echo: false)
      say ''
      value
    end
  end
end

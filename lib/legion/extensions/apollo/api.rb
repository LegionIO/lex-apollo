# frozen_string_literal: true

require 'sinatra/base' unless defined?(Sinatra)
require 'legion/logging'
require 'legion/json'
require 'legion/extensions/apollo/helpers/data_models'
require 'legion/extensions/apollo/helpers/entry_visibility'

module Legion
  module Extensions
    module Apollo
      class Api < Sinatra::Base
        set :host_authorization, permitted: :any
        include Legion::Extensions::Apollo::Helpers::DataModels
        include Legion::Extensions::Apollo::Helpers::EntryVisibility
        extend Legion::Extensions::Apollo::Helpers::DataModels

        class << self
          def stats_payload(now: Time.now)
            return { error: 'apollo_data_not_available' } if data_model_entry.nil?

            entries = data_model_entry
            by_status = grouped_counts(entries, :status)
            by_status['active'] = entries.exclude(status: 'archived').count

            stats = {
              total_entries:   entries.count,
              recent_24h:      entries.where { created_at >= (now - 86_400) }.count,
              avg_confidence:  average_confidence(entries),
              by_status:       by_status,
              by_content_type: grouped_counts(entries, :content_type)
            }
            stats[:total_relations] = data_model_relation.count unless data_model_relation.nil?
            stats
          end

          private

          def grouped_counts(entries, column)
            entries.group_and_count(column).all.to_h { |row| [row[column].to_s, row[:count]] }
          end

          def average_confidence(entries)
            avg = entries.avg(:confidence)
            avg&.to_f&.round(3)
          end
        end

        before do
          content_type :json
        end

        helpers do
          include Legion::Logging::Helper
          include Legion::JSON::Helper

          def json_body
            body = request.body&.read
            return {} if body.nil? || body.empty?

            payload = Legion::JSON.load(body)
            halt 403, json_dump(entry_rejection) if entry_restricted?(payload: payload)
            halt 400, json_dump({ error: 'JSON object required' }) unless payload.is_a?(Hash)

            payload
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: 'apollo.api.json_body')
            halt 400, json_dump({ error: 'invalid JSON' })
          end
        end

        helpers do
          def apollo_request_identity(resolve_identity_id: false, **)
            identity = { identity_principal_id: nil, identity_id: nil, identity_canonical_name: nil }
            claims = env['legion.auth']
            caller = env['legion.principal']
            return identity unless claims.is_a?(Hash) && !claims.empty? && caller
            return identity if caller.canonical_name.to_s.empty?

            return identity unless defined?(Legion::Data::Model::Identity::Principal)

            principal = Legion::Data::Model::Identity::Principal[
              canonical_name: caller.canonical_name, kind: caller.kind.to_s, active: true
            ]
            return identity unless principal && principal[:id].is_a?(Integer) && principal[:id].positive?

            identity[:identity_principal_id] = principal[:id]
            identity[:identity_canonical_name] = caller.canonical_name
            identity[:identity_id] = apollo_request_identity_id(caller: caller, principal_id: principal[:id]) if resolve_identity_id
            identity
          rescue Sequel::Error => e
            handle_exception(e, level: :warn, operation: 'apollo.api.request_identity')
            { identity_principal_id: nil, identity_id: nil, identity_canonical_name: nil }
          end

          def apollo_request_identity_id(caller:, principal_id:, **)
            return unless defined?(Legion::Data::Model::Identity::Provider) && defined?(Legion::Data::Model::Identity::Identity)
            return if caller.source.nil? || caller.principal_id.nil?

            provider = Legion::Data::Model::Identity::Provider[name: caller.source.to_s]
            return unless provider

            identity = Legion::Data::Model::Identity::Identity[
              principal_id: principal_id, provider_id: provider[:id], provider_identity_key: caller.principal_id.to_s, active: true
            ]
            identity && identity[:id]
          end
        end

        helpers do
          def runner
            Legion::Extensions::Apollo::Runners::Knowledge
          end

          def expertise_runner
            Legion::Extensions::Apollo::Runners::Expertise
          end
        end

        # Health check
        get '/api/apollo/health' do
          available = !data_model_entry.nil?
          json_dump({ status: available ? 'ok' : 'degraded', data_available: available })
        end

        # Query knowledge (semantic search)
        post '/api/apollo/query' do
          req = json_body
          halt 400, json_dump({ error: 'query is required' }) unless req[:query]

          query_options = {
            query:                   req[:query],
            tags:                    req[:tags],
            tag_match:               req[:tag_match] || :any,
            exclude_source_agents:   req[:exclude_source_agents] || [],
            domain:                  req[:domain],
            agent_id:                req[:agent_id] || 'api',
            requesting_principal_id: apollo_request_identity[:identity_principal_id] || 0
          }
          query_options[:limit] = req[:limit] if req[:limit]
          query_options[:min_confidence] = req[:min_confidence] if req[:min_confidence]
          query_options[:status] = req[:status] if req.key?(:status)

          result = runner.handle_query(**query_options)
          status result[:success] ? 200 : 500
          json_dump(result)
        end

        # Ingest knowledge
        post '/api/apollo/ingest' do
          req = json_body
          halt 400, json_dump({ error: 'content is required' }) unless req[:content]
          halt 400, json_dump({ error: 'content_type is required' }) unless req[:content_type]
          scope = req.fetch(:access_scope, 'global')
          halt 400, json_dump({ error: 'invalid access_scope' }) unless %w[global private team].include?(scope)
          identity = apollo_request_identity(resolve_identity_id: true)
          if scope != 'global' && identity[:identity_principal_id].nil?
            halt 403, json_dump({ error: 'authenticated principal is required for restricted writes' })
          end

          result = runner.handle_ingest(
            content:              req[:content],
            content_type:         req[:content_type],
            tags:                 req[:tags] || [],
            source_agent:         req[:source_agent] || 'api',
            source_provider:      req[:source_provider],
            source_channel:       req[:source_channel],
            knowledge_domain:     req[:knowledge_domain],
            submitted_by:         req[:submitted_by],
            submitted_from:       req[:submitted_from],
            access_scope:         scope,
            context:              req[:context] || {},
            embedding:            req[:embedding],
            embedding_provenance: req[:embedding_provenance],
            **identity
          )
          status result[:success] ? 201 : 500
          json_dump(result)
        end

        # Graph traversal
        post '/api/apollo/traverse' do
          req = json_body
          halt 400, json_dump({ error: 'entry_id is required' }) unless req[:entry_id]

          result = runner.handle_traverse(
            entry_id:                req[:entry_id],
            depth:                   req[:depth] || Legion::Extensions::Apollo.policy(section: :graph)[:default_depth],
            relation_types:          req[:relation_types],
            agent_id:                req[:agent_id] || 'api',
            requesting_principal_id: apollo_request_identity[:identity_principal_id] || 0
          )
          status result[:success] ? 200 : 500
          json_dump(result)
        end

        # Retrieve relevant (GAIA-compatible)
        post '/api/apollo/retrieve' do
          req = json_body
          halt 400, json_dump({ error: 'query is required' }) unless req[:query]

          retrieve_options = {
            query:                   req[:query],
            tags:                    req[:tags],
            tag_match:               req[:tag_match] || :any,
            exclude_source_agents:   req[:exclude_source_agents] || [],
            domain:                  req[:domain],
            requesting_principal_id: apollo_request_identity[:identity_principal_id] || 0
          }
          retrieve_options[:limit] = req[:limit] if req[:limit]
          retrieve_options[:min_confidence] = req[:min_confidence] if req[:min_confidence]
          retrieve_options[:status] = req[:status] if req.key?(:status)

          result = runner.retrieve_relevant(**retrieve_options)
          status result[:success] ? 200 : 500
          json_dump(result)
        end

        # Deprecate entry
        post '/api/apollo/entries/:id/deprecate' do
          result = runner.deprecate_entry(
            entry_id:                params[:id],
            reason:                  json_body[:reason] || 'deprecated via API',
            requesting_principal_id: apollo_request_identity[:identity_principal_id] || 0
          )
          halt 503, json_dump({ success: false, error: 'apollo_data_not_available' }) if result[:action] == :deprecate

          status_code = if result[:success]
                          200
                        elsif result[:error] == 'entry_not_found'
                          404
                        else
                          500
                        end
          status status_code
          json_dump(result)
        end

        # Domains at risk — must be declared before /:agent_id to avoid routing conflict
        get '/api/apollo/expertise/at-risk' do
          result = expertise_runner.domains_at_risk
          json_dump(result)
        end

        # Expertise for an agent
        get '/api/apollo/expertise/:agent_id' do
          result = expertise_runner.agent_profile(agent_id: params[:agent_id])
          json_dump(result)
        end

        # Statistics
        get '/api/apollo/stats' do
          json_dump(self.class.stats_payload)
        end
      end
    end
  end
end

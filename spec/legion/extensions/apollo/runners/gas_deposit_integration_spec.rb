# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'rbconfig'

RSpec.describe 'Apollo GAS relation persistence' do
  let(:deposit_script) do
    <<~'RUBY'
      require 'sequel'
      require 'rspec'
      require 'spec_helper'
      require 'legion/extensions/apollo/helpers/writeback'
      require 'legion/extensions/apollo/runners/gas'
      require 'fixtures/apollo_database'
      input = Legion::JSON.load($stdin.read)
      input[:entries].each do |entry|
        embedding = ApolloSpecEmbedding.result
        Legion::Data::Model::Apollo::Entry.insert(entry.merge(
          content_hash: Legion::Extensions::Apollo::Helpers::Writeback.content_hash(content: entry[:content]),
          embedding: Legion::JSON.dump(embedding[:vector]), embedding_dimensions: embedding[:dimensions],
          embedding_space_id: embedding[:embedding_provenance][:space_id],
          embedding_provenance: Legion::JSON.dump(embedding[:embedding_provenance])
        ))
      end
      result = Legion::Extensions::Apollo::Runners::Gas.send(
        :gas_phase_deposit, facts: input[:facts], relations: input[:relations], synthesis: [],
        audit_event: { request_id: 'gas-regression', identity_principal_id: 42 }
      )
      puts "APOLLO_RESULT=#{Legion::JSON.dump({ result: result, relations: Legion::Data::Model::Apollo::Relation.all.map(&:values) })}"
    RUBY
  end

  def gas_deposit_state(entries:, facts:, relations:, **)
    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby, '-Ilib', '-Ispec', '-e', deposit_script,
      chdir:      File.expand_path('../../../../..', __dir__),
      stdin_data: Legion::JSON.dump({ entries: entries, facts: facts, relations: relations })
    )
    marker = 'APOLLO_RESULT='
    raise "GAS deposit process failed: #{stderr}\n#{stdout}" unless status.success? && stdout.include?(marker)

    ApolloSpecOutput.parse(stdout)
  end

  it 'links successful deduplicated facts safely and continues after an independent relation write fails' do
    entry = { content_type: 'fact', status: 'candidate', access_scope: 'private', identity_principal_id: 42,
              confidence: 0.5 }
    entries = [entry.merge(id: 1, content: 'stored fact'), entry.merge(id: 2, content: 'target evidence'),
               entry.merge(id: 3, content: 'private evidence', access_scope: 'private', identity_principal_id: 99),
               entry.merge(id: 4, content: 'second fact')]
    facts = [{ content: 'stored fact', content_type: :fact }, { content: '', content_type: :fact },
             { content: 'second fact', content_type: :fact }]
    relation = { from_content: 'stored fact', to_id: 2, relation_type: 'supports_by', confidence: 0.9 }
    relations = [relation, relation.dup, relation.merge(from_content: ''), relation.merge(to_id: 999),
                 relation.merge(to_id: 1), relation.merge(to_id: 3), relation.merge(confidence: 0.2),
                 relation.merge(relation_type: 'unsupported'), relation.merge(from_content: 'second fact', relation_type: 'causes'),
                 relation.merge(from_content: 'second fact', relation_type: 'depends_on')]

    state = gas_deposit_state(entries: entries, facts: facts, relations: relations)

    expect(state[:result]).to include(deposited: 2, failed: 1, facts: 2, synthesis: 0,
                                      relations: 2, relations_failed: 3, relations_skipped: 5)
    expect(state[:relations]).to contain_exactly(
      hash_including(from_entry_id: 1, to_entry_id: 2, relation_type: 'supports_by'),
      hash_including(from_entry_id: 4, to_entry_id: 2, relation_type: 'depends_on')
    )
  end
end

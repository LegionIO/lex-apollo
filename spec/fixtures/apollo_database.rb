# frozen_string_literal: true

require 'sequel'
require 'legion/data'

# Use legion-data's actual models against a fresh in-memory schema. The check
# constraints supply deterministic failures for the transaction and retry specs.
database = Sequel.sqlite
Legion::Data::Connection.sequel = database
Sequel::Model.db = database

database.create_table(:apollo_entries) do
  primary_key :id
  %i[content content_type content_hash status source_agent source_provider source_channel source_context tags knowledge_domain
     submitted_by submitted_from identity_canonical_name embedding embedding_space_id embedding_provenance forget_reason].each do |field|
    String field
  end
  String :access_scope, default: 'global'
  Float :confidence
  Integer :identity_principal_id
  Integer :identity_id
  Integer :embedding_dimensions
  Integer :access_count, default: 0
  TrueClass :is_inference, null: false, default: false
  TrueClass :is_latest, null: false, default: true
  DateTime :expires_at
  DateTime :created_at, default: Sequel::CURRENT_TIMESTAMP
  DateTime :updated_at
  DateTime :confirmed_at
  check(Sequel.~(content: 'entry failure'))
  check(Sequel.~(content: 'protected', status: 'archived'))
end
owner = Sequel.case({ { access_scope: 'global' } => 0 }, Sequel.function(:coalesce, :identity_principal_id, 0))
database.add_index(:apollo_entries, [:content_hash, :access_scope, owner], unique: true,
                   name: :idx_apollo_content_hash_owner, where: Sequel.~(status: 'archived') & Sequel.~(content_hash: nil))

database.create_table(:apollo_relations) do
  primary_key :id
  foreign_key :from_entry_id, :apollo_entries, null: false
  foreign_key :to_entry_id, :apollo_entries, null: false
  String :relation_type
  String :source_agent
  Float :weight
  check(Sequel.~(relation_type: 'causes'))
end

database.create_table(:apollo_expertise) do
  primary_key :id
  String :agent_id
  String :domain
  Float :proficiency
  Integer :entry_count
  DateTime :last_active_at
  check(Sequel.~(agent_id: 'fail-expertise'))
end

database.create_table(:apollo_access_log) do
  primary_key :id
  Integer :entry_id
  String :agent_id
  String :action
  check(Sequel.~(agent_id: 'fail-audit'))
end

database.create_table(:identity_principals) do
  primary_key :id
  String :canonical_name
  String :kind
  TrueClass :active, default: true
end

database.create_table(:identity_providers) do
  primary_key :id
  String :name
end

database.create_table(:identity_provider_capabilities) do
  primary_key :id
  Integer :provider_id
  String :capability_key
end

database.create_table(:identities) do
  primary_key :id
  Integer :principal_id
  Integer :provider_id
  String :provider_identity_key
  TrueClass :active, default: true
end

database.create_table(:identity_group_memberships) do
  primary_key :id
  Integer :principal_id
  Integer :group_id
  String :status, default: 'active'
  DateTime :expires_at
end

database.create_table(:task_logs) do
  primary_key :id
  String :uuid
  String :entry
  String :access_scope, default: 'global'
  Integer :identity_principal_id
  Integer :identity_id
  DateTime :created
  DateTime :created_at
end

require 'legion/data/models/apollo/entries'
require 'legion/data/models/apollo/access_log'
require 'legion/data/models/apollo/expertise'
require 'legion/data/models/apollo/relation'
require 'legion/data/models/identity/principal'
require 'legion/data/models/identity/providers'
require 'legion/data/models/identity/identity'
require 'legion/data/models/identity/group_memberships'
require 'legion/data/models/task_log'

Legion::Settings[:data][:connected] = true

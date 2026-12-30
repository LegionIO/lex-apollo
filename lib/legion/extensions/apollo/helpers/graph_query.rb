# frozen_string_literal: true

require 'legion/extensions/apollo/helpers/entry_visibility'

module Legion
  module Extensions
    module Apollo
      module Helpers
        module GraphQuery
          include Legion::Extensions::Apollo::Helpers::EntryVisibility

          private

          def graph_traverse(entry_id:, depth:, spread_factor:, min_activation:, relation_types: nil, requesting_principal_id: nil, **)
            columns = %i[id content content_type confidence tags source_agent knowledge_domain source_provider source_channel source_context content_hash]
            visible = Legion::Data::Model::Apollo::Entry.select(*columns).where(&current_entry)
                                                        .where(entry_visibility(requesting_principal_id: requesting_principal_id))
            edges = Legion::Data::Model::Apollo::Relation.select(:from_entry_id, :to_entry_id, :weight)
            edges = edges.where(relation_type: relation_types) if relation_types&.any?

            seed = visible.where(id: entry_id).select_append(Sequel.as(0, :depth), Sequel.cast(1.0, 'double precision').as(:activation))
            activation = Sequel[:graph][:activation] * spread_factor * Sequel[:edge][:weight]
            hop = visible.from_self(alias: :node)
                         .join(edges.as(:edge), to_entry_id: Sequel[:node][:id])
                         .join(:graph, id: Sequel[:edge][:from_entry_id])
                         .where(Sequel[:graph][:depth] < depth).where(activation > min_activation)
                         .select_all(:node).select_append((Sequel[:graph][:depth] + 1).as(:depth),
                                                          Sequel.cast(activation, 'double precision').as(:activation))

            # Keep the strongest path and use the fewest hops to break ties.
            rank = Sequel.function(:row_number).over(partition: :id, order: [Sequel.desc(:activation), :depth])
            Legion::Data::Model::Apollo::Entry.with_recursive(:graph, seed, hop).from(:graph)
                                              .select_all(:graph).select_append(rank.as(:activation_rank)).from_self(alias: :ranked)
                                              .where(activation_rank: 1).select(*columns, :depth, :activation).order(:id).all
          end
        end
      end
    end
  end
end

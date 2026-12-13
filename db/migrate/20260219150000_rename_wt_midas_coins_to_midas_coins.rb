# frozen_string_literal: true

# Upgrade path for apps that still carry the pre-0.2.0 `wt_midas_coins` table.
# A fresh install never has that table (CreateMidasCoins builds `midas_coins`
# directly), so the whole body is guarded on it existing.
class RenameWtMidasCoinsToMidasCoins < ActiveRecord::Migration[6.1]
  LEGACY_INDEXES = {
    'index_wt_midas_coins_on_resource_and_role' => 'index_midas_coins_on_resource_and_role',
    'index_wt_midas_coins_on_resource' => 'index_midas_coins_on_resource'
  }.freeze

  def up
    return unless table_exists?(:wt_midas_coins)

    rename_table :wt_midas_coins, :midas_coins
    LEGACY_INDEXES.each do |old_name, new_name|
      rename_index :midas_coins, old_name, new_name if index_name_exists?(:midas_coins, old_name)
    end
  end

  def down
    # Intentionally a no-op: the rename is not reversed on rollback.
  end
end

# Two additive tables for the preview Zakat assessment. Nothing existing is
# altered: Hanbali facts Sure does not record (purpose, acquisition method,
# ownership share, metal weight and purity) live beside the account they
# describe, one declaration per account and user, and saved assessments are
# immutable snapshots visible to their creator only.
class CreateZakatTables < ActiveRecord::Migration[8.1]
  def change
    create_table :zakat_asset_profiles, id: :uuid do |t|
      t.references :account, null: false, type: :uuid, index: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, type: :uuid, foreign_key: { on_delete: :cascade }
      t.string :purpose
      t.string :acquisition_method
      t.boolean :trade_intention_at_acquisition
      t.decimal :ownership_percentage, precision: 7, scale: 4
      t.date :held_since
      t.string :metal
      t.string :metal_form
      t.decimal :gross_weight, precision: 19, scale: 6
      t.decimal :non_metal_weight, precision: 19, scale: 6
      t.string :weight_unit
      t.decimal :karat, precision: 6, scale: 3
      t.decimal :fineness, precision: 7, scale: 6
      t.timestamps

      t.index [ :account_id, :user_id ], unique: true
      t.check_constraint "ownership_percentage IS NULL OR (ownership_percentage > 0 AND ownership_percentage <= 100)",
                         name: "chk_zakat_asset_profiles_ownership_percentage"
      t.check_constraint "gross_weight IS NULL OR gross_weight > 0", name: "chk_zakat_asset_profiles_gross_weight"
      t.check_constraint "karat IS NULL OR (karat > 0 AND karat <= 24)", name: "chk_zakat_asset_profiles_karat"
      t.check_constraint "fineness IS NULL OR (fineness > 0 AND fineness <= 1)", name: "chk_zakat_asset_profiles_fineness"
    end

    create_table :zakat_assessments, id: :uuid do |t|
      t.references :family, null: false, type: :uuid, foreign_key: { on_delete: :cascade }
      t.references :created_by, null: false, type: :uuid, index: false, foreign_key: { to_table: :users, on_delete: :cascade }
      t.date :assessed_on, null: false
      t.string :policy_id, null: false
      t.string :policy_version, null: false
      t.string :completeness, null: false
      t.jsonb :snapshot, null: false, default: {}
      t.timestamps

      t.index [ :created_by_id, :created_at ]
    end
  end
end

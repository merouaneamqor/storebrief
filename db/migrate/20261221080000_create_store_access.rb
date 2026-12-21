# New store staff join from a single-use link or a store poster QR code.
# Only token digests are stored; access is temporary until a manager keeps the person.
class CreateStoreAccess < ActiveRecord::Migration[8.1]
  def change
    create_table :store_access_links do |t|
      t.references :tenant, null: false, foreign_key: true
      t.references :org_unit, null: false, foreign_key: true
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.references :tenant_role, foreign_key: true
      t.references :used_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :kind, null: false
      t.string :first_name
      t.string :token_digest, null: false
      t.datetime :expires_at
      t.datetime :used_at
      t.datetime :revoked_at
      t.timestamps
    end
    add_index :store_access_links, :token_digest, unique: true

    create_table :store_access_requests do |t|
      t.references :tenant, null: false, foreign_key: true
      t.references :store_access_link, null: false, foreign_key: true
      t.references :org_unit, null: false, foreign_key: true
      t.references :user, foreign_key: { on_delete: :nullify }
      t.references :decided_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :first_name, null: false
      t.string :status, null: false, default: "pending"
      t.string :token_digest, null: false
      t.datetime :decided_at
      t.timestamps
    end
    add_index :store_access_requests, :token_digest, unique: true
    add_index :store_access_requests, [ :org_unit_id, :status ]

    add_column :memberships, :expires_at, :datetime
    add_column :users, :joined_by_link, :boolean, null: false, default: false
    add_column :users, :pin_digest, :string
    add_column :users, :pin_failed_attempts, :integer, null: false, default: 0
    add_column :users, :pin_locked_until, :datetime
    change_column_null :users, :email, true
  end
end

# Someone scanned a store poster and asked to join. Nothing is granted until a
# manager of that store approves it.
class StoreAccessRequest < ApplicationRecord
  STATUSES = %w[pending approved rejected].freeze
  PENDING_TTL = 24.hours

  belongs_to :tenant
  belongs_to :store_access_link
  belongs_to :org_unit
  belongs_to :user, optional: true
  belongs_to :decided_by, class_name: "User", optional: true

  validates :first_name, presence: true, length: { maximum: 60 }
  validates :status, inclusion: { in: STATUSES }
  validates :token_digest, presence: true, uniqueness: true

  scope :pending, -> { where(status: "pending").where(created_at: PENDING_TTL.ago..) }

  def pending?
    status == "pending" && created_at > PENDING_TTL.ago
  end

  def approved?
    status == "approved"
  end
end

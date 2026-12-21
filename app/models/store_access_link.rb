# A way into one store without a password: a single-use personal link, or a
# store poster QR code whose scans must be approved by a manager. Only the
# SHA-256 digest of the token is stored.
class StoreAccessLink < ApplicationRecord
  KINDS = %w[personal poster].freeze
  PERSONAL_TTL = 72.hours

  belongs_to :tenant
  belongs_to :org_unit
  belongs_to :created_by, class_name: "User", optional: true
  belongs_to :used_by, class_name: "User", optional: true
  belongs_to :tenant_role, optional: true
  has_many :store_access_requests, dependent: :delete_all

  validates :kind, inclusion: { in: KINDS }
  validates :first_name, presence: true, length: { maximum: 60 }, if: :personal?
  validates :token_digest, presence: true, uniqueness: true
  validate :store_in_tenant
  validate :role_for_store_staff

  scope :not_revoked, -> { where(revoked_at: nil) }
  scope :posters, -> { where(kind: "poster") }
  scope :personal_links, -> { where(kind: "personal") }

  def self.digest(token)
    Digest::SHA256.hexdigest(token.to_s)
  end

  # Returns [link, raw_token]. The raw token is shown once and never stored.
  def self.issue!(tenant:, store:, by:, kind:, first_name: nil, tenant_role: nil)
    token = SecureRandom.urlsafe_base64(32)
    link = create!(
      tenant: tenant, org_unit: store, created_by: by, kind: kind,
      first_name: first_name.to_s.strip.presence, tenant_role: tenant_role,
      token_digest: digest(token),
      expires_at: kind == "personal" ? Time.current + PERSONAL_TTL : nil
    )
    [ link, token ]
  end

  def self.find_usable(tenant, token)
    return if token.blank? || token.to_s.length > 100

    link = tenant.store_access_links.not_revoked.find_by(token_digest: digest(token))
    link if link&.usable?
  end

  def personal?
    kind == "personal"
  end

  def poster?
    kind == "poster"
  end

  def expired?
    expires_at.present? && expires_at <= Time.current
  end

  def usable?
    revoked_at.nil? && !expired? && !(personal? && used_at.present?)
  end

  def revoke!
    update!(revoked_at: Time.current) if revoked_at.nil?
  end

  private

  def store_in_tenant
    return if org_unit.nil? || (org_unit.store? && org_unit.tenant_id == tenant_id)

    errors.add(:org_unit, :invalid)
  end

  def role_for_store_staff
    return if tenant_role.nil? || (tenant_role.tenant_id == tenant_id && tenant_role.base_role == "store")

    errors.add(:tenant_role, :invalid)
  end
end

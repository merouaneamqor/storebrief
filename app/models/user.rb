class User < ApplicationRecord
  LOCALES = %w[fr en es ar].freeze

  has_secure_password validations: false

  belongs_to :tenant
  has_one :oidc_identity, dependent: :destroy
  has_many :memberships, dependent: :destroy
  has_many :org_units, through: :memberships
  has_many :authored_communications, class_name: "Communication", foreign_key: :author_id, dependent: :restrict_with_exception, inverse_of: :author
  has_many :audited_visits, class_name: "Visit", foreign_key: :auditor_id, dependent: :restrict_with_exception, inverse_of: :auditor
  has_many :notification_logs, dependent: :nullify
  has_many :push_subscriptions, dependent: :destroy
  has_one :report_subscription, dependent: :destroy

  scope :super_admins, -> { where(super_admin: true) }

  validates :name, presence: true
  # Store staff who joined by link or QR may have no email; everyone else needs one.
  validates :email, presence: true, unless: :joined_by_link?
  validates :email, uniqueness: { scope: :tenant_id }, allow_nil: true
  validates :pin, format: { with: /\A\d{4}\z/ }, allow_nil: true
  validates :email, uniqueness: { conditions: -> { super_admins } }, if: :super_admin?
  validates :locale, inclusion: { in: LOCALES }
  validates :password, length: { minimum: 6 }, allow_nil: true
  validates :password, confirmation: true, if: -> { password.present? }

  # Integration tests often create users outside TenantHelpers; accept the
  # privacy notice by default so the CNDP gate does not redirect the suite.
  before_validation :default_test_privacy_acceptance, on: :create, if: -> { Rails.env.test? }

  def default_test_privacy_acceptance
    self.privacy_notice_accepted_at ||= Time.current
  end
  private :default_test_privacy_acceptance

  def hq?
    permission_memberships.any? { |membership| membership.workflow_role == "hq" }
  end

  PIN_MAX_ATTEMPTS = 5
  PIN_LOCK = 15.minutes

  attr_reader :pin

  def store?
    memberships.active.exists?(role: "store")
  end

  # A four-digit PIN lets someone who joined by link sign back in at their store.
  def pin=(value)
    @pin = value.to_s.presence
    self.pin_digest = @pin && @pin.match?(/\A\d{4}\z/) ? BCrypt::Password.create(@pin, cost: pin_cost) : nil
  end

  def pin_cost
    ActiveModel::SecurePassword.min_cost ? BCrypt::Engine::MIN_COST : BCrypt::Engine.cost
  end
  private :pin_cost

  def pin_set?
    pin_digest.present?
  end

  def pin_locked?
    pin_locked_until.present? && pin_locked_until > Time.current
  end

  # Five wrong PINs lock PIN sign-in for 15 minutes.
  def authenticate_pin(value)
    return false if !pin_set? || pin_locked?

    if BCrypt::Password.new(pin_digest).is_password?(value.to_s)
      update_columns(pin_failed_attempts: 0, pin_locked_until: nil) if pin_failed_attempts.positive?
      true
    else
      attempts = pin_failed_attempts + 1
      locked_until = attempts >= PIN_MAX_ATTEMPTS ? Time.current + PIN_LOCK : nil
      update_columns(pin_failed_attempts: locked_until ? 0 : attempts, pin_locked_until: locked_until)
      false
    end
  end

  def area?
    permission_memberships.any? { |membership| membership.workflow_role == "area" }
  end

  def permission_memberships
    memberships.includes(:tenant_role, :org_unit).to_a.select { |m| m.org_unit.tenant_id == tenant_id && m.active? }
  end

  def allows?(capability, org_unit: nil, tenant_wide: false)
    return false if org_unit && org_unit.tenant_id != tenant_id

    permission_memberships.any? do |membership|
      membership.allows?(capability) && (!org_unit || membership.covers?(org_unit)) && (!tenant_wide || membership.tenant_wide?)
    end
  end

  def permitted_store_ids(*capabilities)
    permission_memberships.select { |membership| capabilities.all? { |capability| membership.allows?(capability) } }.flat_map do |membership|
      if membership.role == "hq" && membership.tenant_role_id.nil?
        tenant.org_units.stores.ids
      else
        membership.org_unit.descendant_stores.where(tenant_id: tenant_id).ids
      end
    end.uniq
  end

  def built_in_hq?
    memberships.where(role: "hq", tenant_role_id: nil).exists?
  end

  def primary_membership
    memberships.includes(:org_unit).order(:id).first
  end

  def store_org_unit
    memberships.includes(:org_unit).find { |m| m.role == "store" && m.active? }&.org_unit
  end

  def area_org_unit
    permission_memberships.find { |m| m.workflow_role == "area" }&.org_unit
  end

  def arabic?
    locale == "ar"
  end

  def privacy_notice_accepted?
    privacy_notice_accepted_at.present?
  end

  def whatsapp_alerts_consented?
    whatsapp_alerts_consent_at.present?
  end

  def operational_email_allowed?
    !operational_email_opt_out?
  end
end

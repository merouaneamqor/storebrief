module Vazivo
  # Store staff who join by link or QR: who may invite, how a member is
  # created, and how temporary access is kept or ended. New members always get
  # store access only, whatever the link or request says.
  module StoreAccess
    TEMPORARY_ACCESS = 30.days

    module_function

    # HQ with organisation rights invites to any store; a built-in store
    # member who did not join by link invites to their own store.
    def can_invite?(user, store)
      return false if user.nil? || store.nil? || !store.store? || user.joined_by_link?
      return false unless store.tenant_id == user.tenant_id || user.super_admin?
      return true if hq_inviter?(user)

      user.memberships.active.exists?(org_unit_id: store.id, role: "store", tenant_role_id: nil)
    end

    def can_invite_anywhere?(user)
      return false if user.nil? || user.joined_by_link?

      hq_inviter?(user) || user.memberships.active.exists?(role: "store", tenant_role_id: nil)
    end

    def hq_inviter?(user)
      user.super_admin? || user.allows?(:manage_org, tenant_wide: true)
    end

    def invitable_stores(user, tenant)
      stores = tenant.org_units.stores.order(:name)
      return stores if hq_inviter?(user)

      stores.where(id: user.memberships.active.where(role: "store", tenant_role_id: nil).select(:org_unit_id))
    end

    def redeem!(link, locale: "fr")
      link.with_lock do
        raise ArgumentError, I18n.t("store_access.join.invalid") unless link.personal? && link.usable?

        user = create_member!(link: link, first_name: link.first_name, locale: locale)
        link.update!(used_at: Time.current, used_by: user)
        user
      end
    end

    # Returns [request, raw_token]; the raw token lives only in the browser session.
    def request!(link, first_name:)
      raise ArgumentError, I18n.t("store_access.join.invalid") unless link.poster? && link.usable?

      token = SecureRandom.urlsafe_base64(32)
      request = link.store_access_requests.create!(
        tenant: link.tenant, org_unit: link.org_unit,
        first_name: first_name.to_s.strip, token_digest: StoreAccessLink.digest(token)
      )
      [ request, token ]
    end

    def approve!(request, by:)
      request.with_lock do
        raise ArgumentError, I18n.t("store_access.requests.not_pending") unless request.pending?

        user = create_member!(link: request.store_access_link, first_name: request.first_name)
        request.update!(status: "approved", user: user, decided_by: by, decided_at: Time.current)
        user
      end
    end

    def reject!(request, by:)
      request.with_lock do
        raise ArgumentError, I18n.t("store_access.requests.not_pending") unless request.pending?

        request.update!(status: "rejected", decided_by: by, decided_at: Time.current)
      end
    end

    def keep!(membership)
      membership.update!(expires_at: nil)
    end

    def end_access!(membership)
      membership.update!(expires_at: Time.current)
    end

    def create_member!(link:, first_name:, locale: "fr")
      User.transaction do
        user = link.tenant.users.create!(
          name: first_name, email: nil, joined_by_link: true,
          locale: User::LOCALES.include?(locale.to_s) ? locale.to_s : "fr"
        )
        user.memberships.create!(
          org_unit: link.org_unit, role: "store", tenant_role: link.tenant_role,
          expires_at: Time.current + TEMPORARY_ACCESS
        )
        user
      end
    end
  end
end

# frozen_string_literal: true

class SessionsController < ApplicationController
  include Authentication

  layout "marketing"

  # Failed password attempts allowed per window, per account and per address.
  # Only failures count, so busy shared networks (a store's wifi) are not
  # locked out by people signing in normally.
  LOGIN_FAILURE_WINDOW = 15.minutes
  LOGIN_FAILURES_PER_EMAIL = 10
  LOGIN_FAILURES_PER_IP = 50

  # Tests swap in a memory store; the app uses Rails.cache.
  class_attribute :login_attempts_store, default: nil

  skip_before_action :require_login, only: %i[new create]
  skip_before_action :bind_session_tenant, only: %i[new create]

  def new
    @login_tenant = login_tenant
    return unless current_user
    return redirect_to(app_root_path) if current_user.super_admin?
    redirect_to(app_root_path) if !host_tenant? || current_user.tenant_id == Current.tenant.id
  end

  def create
    email = params[:email].to_s.downcase.strip
    slug = params[:tenant_slug].to_s.strip
    tenant = login_tenant
    return render_login_throttled(tenant) if login_throttled?(email)

    if !host_tenant? && slug.present? && tenant.nil?
      flash.now[:alert] = t("auth.invalid")
      @login_tenant = nil
      render :new, status: :unprocessable_entity
      return
    end

    user = tenant&.users&.find_by(email: email)
    user ||= User.super_admins.find_by(email: email)

    if tenant&.sso_enforced? && !user&.super_admin?
      flash.now[:alert] = t("auth.sso_required")
      @login_tenant = tenant
      render :new, status: :unprocessable_entity
      return
    end

    if user&.authenticate(params[:password].to_s) && tenant_matches_host?(user)
      acting = acting_tenant_for(user, tenant)
      establish_session!(user, acting_tenant: acting)
    else
      record_login_failure(email)
      flash.now[:alert] = t("auth.invalid")
      @login_tenant = tenant
      render :new, status: :unprocessable_entity
    end
  end

  def destroy
    reset_session
    redirect_to login_path, notice: t("auth.signed_out")
  end

  private

  def login_failure_keys(email)
    keys = { "login-failures:ip:#{request.remote_ip}" => LOGIN_FAILURES_PER_IP }
    keys["login-failures:email:#{email}"] = LOGIN_FAILURES_PER_EMAIL if email.present?
    keys
  end

  def login_throttled?(email)
    login_failure_keys(email).any? { |key, limit| login_attempts_cache.read(key, raw: true).to_i >= limit }
  end

  def record_login_failure(email)
    login_failure_keys(email).each_key do |key|
      login_attempts_cache.increment(key, 1, expires_in: LOGIN_FAILURE_WINDOW)
    end
  end

  def render_login_throttled(tenant)
    flash.now[:alert] = t("auth.too_many_attempts")
    @login_tenant = tenant
    render :new, status: :too_many_requests
  end

  def login_attempts_cache
    self.class.login_attempts_store || Rails.cache
  end

  def login_tenant
    return Current.tenant if host_tenant?

    slug = params[:tenant_slug].to_s.strip.downcase
    return if slug.blank?

    Tenant.find_by(slug: slug)
  end

  def tenant_matches_host?(user)
    return true if user.super_admin?
    return true unless host_tenant?

    user.tenant_id == Current.tenant.id
  end

  def acting_tenant_for(user, tenant)
    return Current.tenant if host_tenant?
    return tenant if tenant && user.super_admin?

    user.tenant
  end
end

# Public entry for store staff who join by link or poster QR. No password and
# no email: a personal link signs the person in once, a poster needs a
# manager's approval, and people who already joined sign back in with a PIN.
class JoinController < ApplicationController
  include Authentication

  layout "marketing"

  skip_before_action :require_login
  skip_before_action :bind_session_tenant
  skip_before_action :require_workflow_capability
  before_action :set_link, only: %i[show redeem request_access pin_login]

  rate_limit to: 20, within: 15.minutes, only: %i[show redeem request_access pin_login],
             with: -> { render plain: t("store_access.join.too_many"), status: :too_many_requests }

  def show
    load_pin_members if @link.poster?
  end

  def redeem
    return redirect_to(join_path(params[:token])) unless @link.personal?

    user = Vazivo::StoreAccess.redeem!(@link, locale: I18n.locale)
    establish_session!(user, return_to: today_path)
  rescue ArgumentError
    render :invalid, status: :not_found
  end

  def request_access
    return redirect_to(join_path(params[:token])) unless @link.poster?

    _request, token = Vazivo::StoreAccess.request!(@link, first_name: params[:first_name])
    session[:store_access_request] = token
    redirect_to join_waiting_path
  rescue ActiveRecord::RecordInvalid, ArgumentError
    load_pin_members
    flash.now[:alert] = t("store_access.join.name_required")
    render :show, status: :unprocessable_entity
  end

  def waiting
    @request = find_request
    return render(:invalid, status: :not_found) unless @request

    if @request.approved? && @request.user
      # One sign-in per approval: the browser token stops working now.
      @request.update!(token_digest: StoreAccessLink.digest(SecureRandom.urlsafe_base64(32)))
      session.delete(:store_access_request)
      establish_session!(@request.user, return_to: today_path)
    elsif @request.status == "rejected"
      session.delete(:store_access_request)
      render :rejected
    end
  end

  def pin_login
    return redirect_to(join_path(params[:token])) unless @link.poster?

    user = pin_members.find_by(id: params[:user_id])
    if user&.authenticate_pin(params[:pin])
      establish_session!(user, return_to: today_path)
    else
      load_pin_members
      flash.now[:alert] = user&.pin_locked? ? t("store_access.pin.locked") : t("store_access.pin.invalid")
      render :show, status: :unprocessable_entity
    end
  end

  private

  # Links work only on the brand's own address when one is used.
  def set_link
    digest = StoreAccessLink.digest(params[:token])
    link = StoreAccessLink.not_revoked.find_by(token_digest: digest) if params[:token].to_s.length.between?(20, 100)
    link = nil if link && host_tenant? && link.tenant_id != Current.tenant.id
    if link&.usable?
      @link = link
      @store = link.org_unit
      Current.tenant ||= link.tenant
    else
      render :invalid, status: :not_found
    end
  end

  def find_request
    token = session[:store_access_request]
    return if token.blank?

    StoreAccessRequest.find_by(token_digest: StoreAccessLink.digest(token))
  end

  # People who joined this store by link, still have access, and set a PIN.
  def pin_members
    @link.tenant.users.where(joined_by_link: true).where.not(pin_digest: nil)
         .joins(:memberships).merge(Membership.active).where(memberships: { org_unit_id: @store.id })
  end

  def load_pin_members
    @pin_members = pin_members.order(:name).to_a
  end
end

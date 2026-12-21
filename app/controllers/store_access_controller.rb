# HQ and store managers invite new staff by link or poster QR, approve poster
# requests, and keep or end temporary access.
class StoreAccessController < ApplicationController
  before_action :require_inviter
  before_action :set_store, except: :index

  def index
    @stores = Vazivo::StoreAccess.invitable_stores(current_user, tenant_scope)
    store = @stores.find_by(id: params[:store_id]) || (@stores.size == 1 ? @stores.first : nil)
    redirect_to store_access_path(store) if store
  end

  def show
    load_store_page
  end

  def create
    kind = params[:kind].to_s
    unless StoreAccessLink::KINDS.include?(kind)
      redirect_to store_access_path(@store), alert: t("store_access.links.invalid")
      return
    end

    tenant_role = tenant_scope.tenant_roles.where(base_role: "store").find_by(id: params[:tenant_role_id]) if params[:tenant_role_id].present?
    StoreAccessLink.transaction do
      # One poster per store: a new one replaces the old.
      tenant_scope.store_access_links.posters.not_revoked.where(org_unit: @store).find_each(&:revoke!) if kind == "poster"
      @new_link, token = StoreAccessLink.issue!(
        tenant: tenant_scope, store: @store, by: current_user, kind: kind,
        first_name: params[:first_name], tenant_role: tenant_role
      )
      @new_link_url = join_url(token)
    end
    load_store_page
    render :show, status: :created
  rescue ActiveRecord::RecordInvalid => e
    redirect_to store_access_path(@store), alert: e.record.errors.full_messages.to_sentence
  end

  def revoke
    link = tenant_scope.store_access_links.where(org_unit: @store).find(params[:link_id])
    link.revoke!
    redirect_to store_access_path(@store), notice: t("store_access.links.revoked")
  end

  def approve
    request_record = pending_requests.find(params[:request_id])
    user = Vazivo::StoreAccess.approve!(request_record, by: current_user)
    redirect_to after_decision_path, notice: t("store_access.requests.approved", name: user.name)
  rescue ArgumentError => e
    redirect_to after_decision_path, alert: e.message
  end

  def reject
    request_record = pending_requests.find(params[:request_id])
    Vazivo::StoreAccess.reject!(request_record, by: current_user)
    redirect_to after_decision_path, notice: t("store_access.requests.rejected", name: request_record.first_name)
  rescue ArgumentError => e
    redirect_to after_decision_path, alert: e.message
  end

  def keep
    Vazivo::StoreAccess.keep!(temporary_membership)
    redirect_to store_access_path(@store), notice: t("store_access.members.kept")
  end

  def end_access
    Vazivo::StoreAccess.end_access!(temporary_membership)
    redirect_to store_access_path(@store), notice: t("store_access.members.ended")
  end

  private

  def require_inviter
    return if Vazivo::StoreAccess.can_invite_anywhere?(current_user)

    redirect_to app_root_path, alert: t("store_access.not_allowed")
  end

  def set_store
    @store = tenant_scope.org_units.stores.find(params[:store_id])
    return if Vazivo::StoreAccess.can_invite?(current_user, @store)

    redirect_to app_root_path, alert: t("store_access.not_allowed")
  end

  def load_store_page
    @tenant_roles = tenant_scope.tenant_roles.where(base_role: "store").order(:name)
    @requests = pending_requests.order(:created_at).to_a
    @links = tenant_scope.store_access_links.personal_links.not_revoked
                         .where(org_unit: @store, used_at: nil).where(expires_at: Time.current..)
                         .order(created_at: :desc).to_a
    @poster = tenant_scope.store_access_links.posters.not_revoked.find_by(org_unit: @store)
    @members = @store.memberships.where.not(expires_at: nil).includes(:user).order(:expires_at).to_a
  end

  def pending_requests
    tenant_scope.store_access_requests.pending.where(org_unit: @store)
  end

  def temporary_membership
    @store.memberships.joins(:user).where(users: { joined_by_link: true }).find(params[:membership_id])
  end

  def after_decision_path
    params[:return_to] == "today" ? today_path : store_access_path(@store)
  end
end

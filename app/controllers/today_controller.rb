# The store "Today" screen and its one-action task screen.
class TodayController < ApplicationController
  before_action -> { require_feature!(:briefs) }
  before_action :set_store

  def show
    @today = Vazivo::Today.for(store: @store, tenant: tenant_scope)
    @access_requests = if Vazivo::StoreAccess.can_invite?(current_user, @store)
      tenant_scope.store_access_requests.pending.where(org_unit: @store).order(:created_at).to_a
    else
      []
    end
  end

  # One task, one action: see the example, take the photo, finish.
  def task
    @delivery = Delivery.joins(:communication)
                        .where(org_unit_id: @store.id, status: "pending")
                        .where(communications: { tenant_id: tenant_scope.id, status: "sent", format: "task" })
                        .includes(communication: [ :communication_questions, { reference_photo_attachment: :blob } ])
                        .find_by(id: params[:id])
    unless @delivery
      redirect_to today_path, alert: t("execution.today.missing")
      return
    end

    @communication = @delivery.communication
    # Questions and blocked tasks need the full task page.
    redirect_to inbox_path(@delivery) if @communication.communication_questions.any? || @delivery.dependency_blocked?
  end

  private

  def set_store
    @store = current_user.store_org_unit if store_user?
    return if @store

    redirect_to app_root_path, alert: t("execution.today.store_only")
  end
end

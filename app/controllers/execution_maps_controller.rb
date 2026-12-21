# HQ and area heatmap: stores against recent tasks, with drill-down and overdue list.
class ExecutionMapsController < ApplicationController
  before_action -> { require_feature!(:briefs) }
  before_action -> { require_hq_or_area(:monitor) }

  def show
    store_ids = if super_admin?
      tenant_scope.org_units.stores.ids
    else
      current_user.permitted_store_ids(:monitor)
    end
    @map = Vazivo::ExecutionMap.for(
      tenant: tenant_scope,
      store_ids: store_ids,
      unit_id: params[:unit_id],
      unit_filter: hq_user?
    )
  end
end

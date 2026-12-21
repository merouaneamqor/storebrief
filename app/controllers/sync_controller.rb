class SyncController < ApplicationController
  before_action -> { require_feature!(:offline_checklists) }

  def checklist_responses
    payload = params.permit(responses: [ :delivery_id, :item_id, :completed, :notes, :client_uuid, :photo_data ])
    results = []
    # Judged once per delivery, as it stood when this sync started: a queue
    # that completes a delivery can still send its own remaining answers.
    open_deliveries = {}

    Array(payload[:responses]).each do |entry|
      delivery = find_delivery(entry[:delivery_id])
      next unless delivery

      accepting = open_deliveries.fetch(delivery.id) { open_deliveries[delivery.id] = delivery.accepts_store_answers? }
      unless accepting
        # Reported as handled so the phone drops the stale answer from its queue.
        results << { client_uuid: entry[:client_uuid], status: "locked", message: I18n.t("checklists.locked"), delivery_status: delivery.status }
        next
      end

      item = delivery.checklist.checklist_items.find_by(id: entry[:item_id])
      next unless item

      response = delivery.checklist_item_responses.find_or_initialize_by(checklist_item: item)
      response.notes = entry[:notes]
      response.client_uuid = entry[:client_uuid] if entry[:client_uuid].present?
      attach_data_uri(response, entry[:photo_data]) if entry[:photo_data].present?

      completed = ActiveModel::Type::Boolean.new.cast(entry[:completed])
      if completed && item.requires_photo? && !response.evidence_attached?
        results << { client_uuid: entry[:client_uuid], status: "error", message: I18n.t("checklists.evidence_required") }
        next
      end

      response.completed = completed
      response.save!
      delivery.complete_if_ready!
      results << { client_uuid: entry[:client_uuid], status: "ok", delivery_status: delivery.status }
    rescue ActiveRecord::RecordInvalid => e
      results << { client_uuid: entry[:client_uuid], status: "error", message: e.message }
    end

    render json: { results: results }
  end

  private

  def find_delivery(id)
    store = current_user.store_org_unit
    return nil unless store

    ChecklistDelivery.joins(:checklist)
                     .where(org_unit: store, checklists: { tenant_id: tenant_scope.id })
                     .find_by(id: id)
  end

  def attach_data_uri(response, data_uri)
    return unless data_uri.to_s.start_with?("data:")

    match = data_uri.match(/\Adata:(.*?);base64,(.+)\z/)
    return unless match

    io = StringIO.new(Base64.decode64(match[2]))
    response.photo.attach(io: io, filename: "sync-#{SecureRandom.hex(4)}.jpg", content_type: match[1].presence || "image/jpeg")
  end
end

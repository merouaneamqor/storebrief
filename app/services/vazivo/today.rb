module Vazivo
  # The store "Today" screen: what one store should do now, in three states only
  # (to do, late, done). Late work comes first, then priority, then the nearest
  # deadline, and the list stops at five so a new employee is never overwhelmed.
  class Today
    LIMIT = 5

    Item = Struct.new(:key, :kind, :title, :state, :due_at, :priority, :action, :record, :reference_photo, keyword_init: true) do
      def late?
        state == "late"
      end
    end

    Snapshot = Struct.new(:store, :items, :more_count, :todo_count, :late_count, :done_count, keyword_init: true)

    def self.for(store:, tenant:)
      new(store, tenant).snapshot
    end

    def initialize(store, tenant)
      @store = store
      @tenant = tenant
      @now = Time.current
    end

    def snapshot
      open = (task_items + acknowledgement_items + checklist_items).sort_by { |item| sort_key(item) }
      Snapshot.new(
        store: @store,
        items: open.first(LIMIT),
        more_count: [ open.size - LIMIT, 0 ].max,
        todo_count: open.count { |item| !item.late? },
        late_count: open.count(&:late?),
        done_count: done_today_count
      )
    end

    private

    def sort_key(item)
      [ item.late? ? 0 : 1, Communication.priority_rank(item.priority), item.due_at || 100.years.from_now, item.title.to_s ]
    end

    def task_items
      return [] unless @tenant.feature?(:briefs)

      Delivery.current_instances
              .where(org_unit_id: @store.id, status: "pending")
              .where(communications: { tenant_id: @tenant.id, status: "sent", format: "task" })
              .includes(communication: [ :communication_questions, { reference_photo_attachment: :blob } ])
              .reject(&:dependency_blocked?)
              .map { |delivery| task_item(delivery) }
    end

    def task_item(delivery)
      communication = delivery.communication
      action = if communication.communication_questions.any?
        :open
      elsif communication.requires_proof?
        :photo
      else
        :done
      end
      Item.new(
        key: "task-#{delivery.id}",
        kind: "task",
        title: communication.title,
        state: delivery.late? ? "late" : "todo",
        due_at: delivery.due_at,
        priority: communication.priority,
        action: action,
        record: delivery,
        reference_photo: communication.reference_photo.attached? ? communication.reference_photo : nil
      )
    end

    # Explicit acknowledgement exists only with Morocco operations turned on.
    def acknowledgement_items
      return [] unless @tenant.feature?(:briefs) && @tenant.feature?(:morocco_ops)

      Delivery.current_instances
              .where(org_unit_id: @store.id, acknowledged_at: nil)
              .where(communications: {
                tenant_id: @tenant.id, status: "sent", critical_broadcast: true, requires_acknowledgement: true
              })
              .includes(:communication)
              .map do |delivery|
        Item.new(
          key: "broadcast-#{delivery.id}",
          kind: "broadcast",
          title: delivery.communication.title,
          state: delivery.due_at.present? && delivery.due_at < @now ? "late" : "todo",
          due_at: delivery.due_at,
          priority: delivery.communication.priority,
          action: :acknowledge,
          record: delivery
        )
      end
    end

    def checklist_items
      return [] unless @tenant.feature?(:checklists)

      ChecklistDelivery.joins(:checklist)
                       .where(org_unit_id: @store.id, status: "pending")
                       .where(checklists: { tenant_id: @tenant.id, status: "sent" })
                       .includes(:checklist)
                       .map do |delivery|
        Item.new(
          key: "checklist-#{delivery.id}",
          kind: "checklist",
          title: delivery.checklist.title,
          state: delivery.late? ? "late" : "todo",
          due_at: delivery.due_at,
          priority: Communication::DEFAULT_PRIORITY,
          action: :checklist,
          record: delivery
        )
      end
    end

    # Tasks completed or sent for review today, broadcasts acknowledged today,
    # and checklists completed today, in the store's own time zone.
    def done_today_count
      since = Schedule.now.beginning_of_day
      tasks = Delivery.joins(:communication)
                      .where(org_unit_id: @store.id, communications: { tenant_id: @tenant.id, format: "task" })
      done = tasks.where(completed_at: since..).count
      done += tasks.where(status: "pending_approval", updated_at: since..).count
      done += Delivery.joins(:communication)
                      .where(org_unit_id: @store.id, communications: { tenant_id: @tenant.id })
                      .where(acknowledged_at: since..).count
      done + ChecklistDelivery.joins(:checklist)
                              .where(org_unit_id: @store.id, checklists: { tenant_id: @tenant.id })
                              .where(completed_at: since..).count
    end
  end
end

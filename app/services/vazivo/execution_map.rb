module Vazivo
  # HQ heatmap: every permitted store against every task, acknowledgement
  # broadcast and checklist sent in the last two weeks. Each cell links to the
  # store's proof so a manager can drill down, and late cells feed the overdue list.
  class ExecutionMap
    WINDOW_DAYS = 14
    MAX_COLUMNS = 12
    OVERDUE_LIMIT = 25
    STATES = %w[done todo late review].freeze

    Column = Struct.new(:key, :kind, :title, :path, :sent_at, :done, :total, keyword_init: true) do
      def percent
        total.zero? ? nil : (done * 100.0 / total).round
      end
    end
    Cell = Struct.new(:state, :path, :due_at, keyword_init: true)
    Row = Struct.new(:store, :area_name, :cells, keyword_init: true) do
      def done
        cells.count { |cell| cell.state == "done" }
      end

      def total
        cells.count { |cell| cell.state != "none" }
      end

      def percent
        total.zero? ? nil : (done * 100.0 / total).round
      end
    end
    Overdue = Struct.new(:store, :title, :due_at, :path, keyword_init: true)
    UnitOption = Struct.new(:id, :name, keyword_init: true)
    Snapshot = Struct.new(:columns, :rows, :overdue, :overdue_count, :units, :unit_id, :window_days, keyword_init: true)

    def self.for(tenant:, store_ids:, unit_id: nil, unit_filter: true)
      new(tenant, store_ids, unit_id, unit_filter).snapshot
    end

    def initialize(tenant, store_ids, unit_id, unit_filter)
      @tenant = tenant
      @store_ids = Array(store_ids).map(&:to_i).uniq
      @unit_filter = unit_filter
      @unit = unit_filter && unit_id.present? ? tenant.org_units.where.not(unit_type: "store").find_by(id: unit_id) : nil
      @store_ids &= @unit.descendant_stores.ids if @unit
      @now = Time.current
    end

    def snapshot
      stores = @tenant.org_units.stores.where(id: @store_ids).to_a
      columns = build_columns
      rows = stores.map { |store| build_row(store, columns) }
                   .sort_by { |row| [ row.area_name.to_s, row.store.name.to_s ] }
      columns.each_with_index do |column, index|
        cells = rows.map { |row| row.cells[index] }.reject { |cell| cell.state == "none" }
        column.total = cells.size
        column.done = cells.count { |cell| cell.state == "done" }
      end
      overdue = overdue_from(rows, columns)
      Snapshot.new(
        columns: columns,
        rows: rows,
        overdue: overdue.first(OVERDUE_LIMIT),
        overdue_count: overdue.size,
        units: unit_options,
        unit_id: @unit&.id,
        window_days: WINDOW_DAYS
      )
    end

    private

    def routes
      Rails.application.routes.url_helpers
    end

    def since
      WINDOW_DAYS.days.ago
    end

    def build_columns
      return [] if @store_ids.empty?

      (communication_columns + checklist_columns)
        .sort_by { |column| -column.sent_at.to_f }
        .first(MAX_COLUMNS)
        .tap { |columns| load_deliveries(columns) }
    end

    def communication_columns
      return [] unless @tenant.feature?(:briefs)

      recent = Delivery.where(org_unit_id: @store_ids).where(created_at: since..).select(:communication_id)
      @tenant.communications.sent
             .where(id: recent)
             .where("communications.format = 'task' OR (communications.critical_broadcast AND communications.requires_acknowledgement)")
             .order(created_at: :desc)
             .limit(MAX_COLUMNS)
             .map do |communication|
        Column.new(
          key: "communication-#{communication.id}",
          kind: communication.task? ? "task" : "broadcast",
          title: communication.title,
          path: routes.communication_path(communication),
          sent_at: communication.created_at,
          done: 0,
          total: 0
        ).tap { |column| (@records ||= {})[column.key] = communication }
      end
    end

    def checklist_columns
      return [] unless @tenant.feature?(:checklists)

      recent = ChecklistDelivery.where(org_unit_id: @store_ids).where(created_at: since..).select(:checklist_id)
      @tenant.checklists.sent
             .where(id: recent)
             .order(created_at: :desc)
             .limit(MAX_COLUMNS)
             .map do |checklist|
        Column.new(
          key: "checklist-#{checklist.id}",
          kind: "checklist",
          title: checklist.title,
          path: routes.checklist_path(checklist),
          sent_at: checklist.created_at,
          done: 0,
          total: 0
        ).tap { |column| (@records ||= {})[column.key] = checklist }
      end
    end

    def load_deliveries(columns)
      communication_ids = columns.select { |c| c.kind != "checklist" }.map { |c| @records[c.key].id }
      checklist_ids = columns.select { |c| c.kind == "checklist" }.map { |c| @records[c.key].id }
      @deliveries = Delivery.where(communication_id: communication_ids, org_unit_id: @store_ids)
                            .index_by { |delivery| [ delivery.communication_id, delivery.org_unit_id ] }
      @checklist_deliveries = ChecklistDelivery.where(checklist_id: checklist_ids, org_unit_id: @store_ids)
                                               .index_by { |delivery| [ delivery.checklist_id, delivery.org_unit_id ] }
    end

    def build_row(store, columns)
      Row.new(store: store, area_name: area_names[store.parent_id], cells: columns.map { |column| cell_for(column, store) })
    end

    def cell_for(column, store)
      record = @records[column.key]
      if column.kind == "checklist"
        delivery = @checklist_deliveries[[ record.id, store.id ]]
        return Cell.new(state: "none") unless delivery

        Cell.new(state: checklist_state(delivery), due_at: delivery.due_at,
                 path: routes.checklist_path(record, anchor: "store-#{store.id}"))
      else
        delivery = @deliveries[[ record.id, store.id ]]
        return Cell.new(state: "none") unless delivery

        Cell.new(state: delivery_state(delivery, record), due_at: delivery.due_at,
                 path: routes.communication_path(record, anchor: "store-#{store.id}"))
      end
    end

    def delivery_state(delivery, communication)
      unless communication.task?
        return "done" if delivery.acknowledged_at.present?
        return delivery.due_at.present? && delivery.due_at < @now ? "late" : "todo"
      end
      return "done" if delivery.finished?
      return "review" if delivery.pending_approval?

      delivery.late? ? "late" : "todo"
    end

    def checklist_state(delivery)
      return "done" if delivery.finished?

      delivery.late? ? "late" : "todo"
    end

    def overdue_from(rows, columns)
      rows.flat_map do |row|
        row.cells.each_with_index.filter_map do |cell, index|
          next unless cell.state == "late"

          Overdue.new(store: row.store, title: columns[index].title, due_at: cell.due_at, path: cell.path)
        end
      end.sort_by { |item| item.due_at || @now }
    end

    # Name of the nearest area or region above each store, from one query.
    def area_names
      @area_names ||= begin
        units = @tenant.org_units.where.not(unit_type: "store").index_by(&:id)
        units.keys.index_with do |id|
          current = units[id]
          current = units[current.parent_id] while current && !%w[area region].include?(current.unit_type)
          current&.name
        end
      end
    end

    def unit_options
      return [] unless @unit_filter

      @tenant.org_units.where(unit_type: %w[region area]).order(:name)
             .map { |unit| UnitOption.new(id: unit.id, name: unit.name) }
    end
  end
end

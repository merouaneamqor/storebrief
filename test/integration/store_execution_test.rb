require "test_helper"

# The vertical slice: a broadcast with one-tap acknowledgment, a photo-proof task
# with a reference photo, the store "My day" screen and the HQ execution map.
class StoreExecutionTest < ActionDispatch::IntegrationTest
  setup do
    host! "localhost"
    @brand = build_brand("execution", features: { email_alerts: false })
    @tenant = @brand.tenant
  end

  test "HQ sends a photo task with a reference photo and the store finishes it from My day" do
    sign_in(@brand.hq)
    get new_communication_path
    assert_select "input[name='communication[reference_photo]']"
    assert_select "input[name='communication[requires_proof]'][type=checkbox]"

    post communications_path, params: {
      communication: {
        title_fr: "Vitrine promo", body_fr: "Installez la vitrine.", format: "task",
        requires_proof: "1", reference_photo: fixture_file_upload("window.jpg", "image/jpeg")
      },
      org_unit_ids: [ @brand.store.id ], commit: "send"
    }
    task = @tenant.communications.order(:id).last
    assert_equal "sent", task.status
    assert task.requires_proof?
    assert task.reference_photo.attached?
    delivery = task.deliveries.sole

    get communication_path(task)
    assert_select ".reference-photo img"

    delete logout_path
    sign_in(@brand.store_user)
    get today_path
    assert_response :success
    assert_select "#today-task-#{delivery.id} a[href='#{today_task_path(delivery)}']", text: /Take the photo/
    assert_select "#today-task-#{delivery.id} .today-card__thumb"

    get today_task_path(delivery)
    assert_response :success
    assert_select ".reference-photo img"
    assert_select "form[action='#{complete_inbox_path(delivery, return_to: 'today')}'] input[name='proof_files[]'][required]"

    # Without the photo the task stays open.
    post complete_inbox_path(delivery, return_to: "today")
    assert_redirected_to today_path
    assert_equal "pending", delivery.reload.status

    post complete_inbox_path(delivery, return_to: "today"), params: {
      proof_files: [ fixture_file_upload("window.jpg", "image/jpeg") ]
    }
    assert_redirected_to today_path
    assert_equal "completed", delivery.reload.status
    assert delivery.proof_files.attached?

    follow_redirect!
    assert_select "#today-task-#{delivery.id}", count: 0
    assert_select ".today-state--done", text: /1 done/
  end

  test "the reference photo must be an image and is dropped from non-task briefs" do
    sign_in(@brand.hq)
    post communications_path, params: {
      communication: {
        title_fr: "Mauvais fichier", body_fr: "Corps", format: "task",
        reference_photo: fixture_file_upload("notice.pdf", "application/pdf")
      },
      commit: "draft"
    }
    assert_response :unprocessable_entity
    assert_not @tenant.communications.exists?(title_fr: "Mauvais fichier")

    news = @tenant.communications.create!(author: @brand.hq, title_fr: "Info", body_fr: "Corps", format: "news", status: "draft")
    news.reference_photo.attach(fixture_file_upload("window.jpg", "image/jpeg"))
    news.save!
    assert_not news.reload.reference_photo.attached?
  end

  test "My day shows five open items with late work first and acknowledges a broadcast in one tap" do
    travel_to Vazivo::Schedule::ZONE.parse("2026-10-07 10:00") do
      send_task("Inventaire", due_at: Vazivo::Schedule::ZONE.parse("2026-10-09 11:00"))
      send_task("Facing", due_at: Vazivo::Schedule::ZONE.parse("2026-10-07 18:00"))
      late = send_task("Vitrine en retard", due_at: Vazivo::Schedule::ZONE.parse("2026-10-06 09:00"))
      send_task("Prix rayon 4", due_at: Vazivo::Schedule::ZONE.parse("2026-10-08 12:00"))
      send_task("Reserve", due_at: Vazivo::Schedule::ZONE.parse("2026-10-10 12:00"))
      send_task("Etiquettes", due_at: Vazivo::Schedule::ZONE.parse("2026-10-11 12:00"))
      broadcast = @tenant.communications.create!(
        author: @brand.hq, title_fr: "Rappel securite", body_fr: "Sorties libres.", format: "announcement",
        critical_broadcast: true, requires_acknowledgement: true, status: "draft"
      )
      broadcast.send_to!([ @brand.store.id ])
      ack = broadcast.deliveries.sole

      sign_in(@brand.store_user)
      get today_path
      assert_response :success
      assert_select ".today-card", count: Vazivo::Today::LIMIT
      assert_select ".today-card:first-child h2", text: "Vitrine en retard"
      assert_select "#today-task-#{late.deliveries.sole.id}.today-card--late"
      assert_select ".today-state--late", text: /1 late/
      assert_select ".today__more a[href='#{my_tasks_path}']", text: /And 2 more tasks/

      assert_select "#today-broadcast-#{ack.id} form[action='#{broadcast_acknowledgement_path(ack, return_to: 'today')}']"
      post broadcast_acknowledgement_path(ack, return_to: "today")
      assert_redirected_to today_path
      assert ack.reload.acknowledged_at
      follow_redirect!
      assert_select "#today-broadcast-#{ack.id}", count: 0
    end
  end

  test "My day is for store teams only and never shows another store" do
    other = @tenant.org_units.create!(name: "Agadir", unit_type: "store", parent: @brand.region)
    secret = @tenant.communications.create!(author: @brand.hq, title_fr: "Secret Agadir", body_fr: "Corps", format: "task", status: "draft")
    secret.send_to!([ other.id ])

    sign_in(@brand.store_user)
    get today_path
    assert_no_match "Secret Agadir", response.body
    get today_task_path(secret.deliveries.sole)
    assert_redirected_to today_path

    delete logout_path
    sign_in(@brand.hq)
    get today_path
    assert_redirected_to app_root_path
  end

  test "HQ sees the execution map with drill-down links and the overdue list" do
    travel_to Vazivo::Schedule::ZONE.parse("2026-10-07 10:00") do
      second = @tenant.org_units.create!(name: "Ain Sebaa", unit_type: "store", parent: @brand.region)
      done = send_task("Vitrine", due_at: Vazivo::Schedule::ZONE.parse("2026-10-06 09:00"), stores: [ @brand.store, second ])
      done.deliveries.find_by(org_unit: @brand.store).complete!
      open = send_task("Prix", due_at: Vazivo::Schedule::ZONE.parse("2026-10-08 12:00"), stores: [ @brand.store ])
      checklist = @tenant.checklists.create!(author: @brand.hq, title_fr: "Ouverture", status: "sent")
      checklist.checklist_deliveries.create!(org_unit: second, status: "pending", due_at: Vazivo::Schedule::ZONE.parse("2026-10-06 18:00"))

      sign_in(@brand.hq)
      get execution_map_path
      assert_response :success
      assert_select "th.exec-map__col", count: 3
      maarif = "#exec-store-#{@brand.store.id}"
      assert_select "#{maarif} a.exec-cell--done[href='#{communication_path(done, anchor: "store-#{@brand.store.id}")}']"
      assert_select "#{maarif} a.exec-cell--todo[href='#{communication_path(open, anchor: "store-#{@brand.store.id}")}']"
      assert_select "#{maarif} .exec-cell--none"
      assert_select "#exec-store-#{second.id} a.exec-cell--late", count: 2
      assert_select "#exec-overdue-title", text: /Late \(2\)/
      assert_select ".exec-overdue li", count: 2

      get execution_map_path(unit_id: @brand.region.id)
      assert_response :success
      assert_select "select[name=unit_id] option[selected][value='#{@brand.region.id}']"
    end
  end

  test "an area manager sees only their stores and a store user cannot open the map" do
    area = @tenant.org_units.create!(name: "Nord", unit_type: "area", parent: @brand.region)
    north = @tenant.org_units.create!(name: "Tanger", unit_type: "store", parent: area)
    south = @tenant.org_units.create!(name: "Agadir", unit_type: "store", parent: @brand.region)
    area_user = create_user(@tenant, org_unit: area, role: :area, email: "area@execution.test")
    send_task("Tache nord", due_at: 1.day.from_now, stores: [ north, south ])

    sign_in(area_user)
    get execution_map_path
    assert_response :success
    assert_select "#exec-store-#{north.id}"
    assert_select "#exec-store-#{south.id}", count: 0
    assert_select "select[name=unit_id]", count: 0

    delete logout_path
    sign_in(@brand.store_user)
    get execution_map_path
    assert_redirected_to app_root_path
  end

  private

  def send_task(title, due_at:, stores: [ @brand.store ])
    brief = @tenant.communications.create!(author: @brand.hq, title_fr: title, body_fr: "Corps", format: "task", status: "draft")
    brief.send_to!(stores.map(&:id))
    brief.deliveries.update_all(due_at: due_at)
    brief
  end
end

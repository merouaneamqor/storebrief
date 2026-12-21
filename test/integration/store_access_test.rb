require "test_helper"

# New store staff join by personal link or store poster QR, with no password
# or email, and keep access for 30 days unless a manager keeps them.
class StoreAccessTest < ActionDispatch::IntegrationTest
  setup do
    host! "localhost"
    @brand = build_brand("access", features: { email_alerts: false })
    @tenant = @brand.tenant
    @store = @brand.store
  end

  test "HQ creates a personal link that signs the new person in once" do
    sign_in(@brand.hq)
    get store_access_index_path
    assert_redirected_to store_access_path(@store)

    post store_access_links_path(@store), params: { kind: "personal", first_name: "Salma" }
    assert_response :created
    assert_select "#new-access-link svg"
    token = extract_token
    link = @tenant.store_access_links.sole
    assert_equal StoreAccessLink.digest(token), link.token_digest
    assert_not_includes link.attributes.values.map(&:to_s), token

    delete logout_path
    get join_path(token)
    assert_response :success
    assert_match "Salma", response.body

    post redeem_join_path(token)
    assert_redirected_to today_path
    salma = @tenant.users.find_by(name: "Salma")
    assert salma.joined_by_link?
    assert_nil salma.email
    membership = salma.memberships.sole
    assert_equal @store, membership.org_unit
    assert_equal "store", membership.role
    assert_in_delta 30.days.from_now, membership.expires_at, 1.minute
    assert link.reload.used_at

    follow_redirect!
    assert_response :success
    assert_select "a[href='#{edit_pin_path}']"

    delete logout_path
    get join_path(token)
    assert_response :not_found
    post redeem_join_path(token)
    assert_response :not_found
    assert_equal 1, @tenant.users.where(name: "Salma").count
  end

  test "a poster scan waits for a manager, who approves it from My day" do
    manager = @brand.store_user
    sign_in(manager)
    post store_access_links_path(@store, kind: "poster")
    assert_response :created
    token = extract_token

    newcomer = open_session
    newcomer.host! "localhost"
    newcomer.get join_path(token)
    assert_equal 200, newcomer.response.status
    newcomer.post request_join_path(token), params: { first_name: "Youssef" }
    assert_equal join_waiting_path, URI(newcomer.response.location).path
    newcomer.get join_waiting_path
    assert_equal 200, newcomer.response.status
    assert_nil @tenant.users.find_by(name: "Youssef")

    request_record = @tenant.store_access_requests.sole
    get today_path
    assert_select "#today-request-#{request_record.id} form[action='#{approve_store_access_request_path(@store, request_record, return_to: 'today')}']"
    post approve_store_access_request_path(@store, request_record, return_to: "today")
    assert_redirected_to today_path
    youssef = @tenant.users.find_by(name: "Youssef")
    assert youssef.joined_by_link?
    assert_equal @store, youssef.store_org_unit

    newcomer.get join_waiting_path
    assert_equal today_path, URI(newcomer.response.location).path
    # The approval signs in one browser once.
    newcomer.delete logout_path
    newcomer.get join_waiting_path
    assert_equal 404, newcomer.response.status
  end

  test "a declined poster request grants nothing" do
    sign_in(@brand.store_user)
    post store_access_links_path(@store, kind: "poster")
    token = extract_token
    newcomer = open_session
    newcomer.host! "localhost"
    newcomer.post request_join_path(token), params: { first_name: "Inconnu" }
    request_record = @tenant.store_access_requests.sole

    post reject_store_access_request_path(@store, request_record)
    assert_redirected_to store_access_path(@store)
    newcomer.get join_waiting_path
    assert_match "Demande refusée", newcomer.response.body
    assert_nil @tenant.users.find_by(name: "Inconnu")
  end

  test "people who joined by link sign back in with a PIN at the store poster" do
    link, token = StoreAccessLink.issue!(tenant: @tenant, store: @store, by: @brand.hq, kind: "personal", first_name: "Amina")
    _poster, poster_token = StoreAccessLink.issue!(tenant: @tenant, store: @store, by: @brand.hq, kind: "poster")
    post redeem_join_path(token)
    amina = link.reload.used_by

    get edit_pin_path
    patch pin_path, params: { pin: "12ab", pin_confirmation: "12ab" }
    assert_response :unprocessable_entity
    patch pin_path, params: { pin: "4821", pin_confirmation: "4821" }
    assert_redirected_to today_path
    assert amina.reload.pin_set?

    delete logout_path
    get join_path(poster_token)
    assert_select "select[name=user_id] option[value='#{amina.id}']", text: "Amina"
    post pin_login_join_path(poster_token), params: { user_id: amina.id, pin: "0000" }
    assert_response :unprocessable_entity
    post pin_login_join_path(poster_token), params: { user_id: amina.id, pin: "4821" }
    assert_redirected_to today_path

    delete logout_path
    User::PIN_MAX_ATTEMPTS.times { post pin_login_join_path(poster_token), params: { user_id: amina.id, pin: "9999" } }
    assert amina.reload.pin_locked?
    post pin_login_join_path(poster_token), params: { user_id: amina.id, pin: "4821" }
    assert_response :unprocessable_entity
  end

  test "temporary access ends after 30 days unless a manager keeps the person" do
    _link, token = StoreAccessLink.issue!(tenant: @tenant, store: @store, by: @brand.hq, kind: "personal", first_name: "Karim")
    post redeem_join_path(token)
    karim = @tenant.users.find_by(name: "Karim")

    travel 31.days do
      get today_path
      assert_redirected_to login_path
      assert flash[:alert].present?
    end

    membership = karim.memberships.sole
    sign_in(@brand.store_user)
    get store_access_path(@store)
    assert_select "#access-member-#{membership.id}", text: /Karim/
    post keep_store_access_member_path(@store, membership)
    assert_nil membership.reload.expires_at
  end

  test "only HQ and the store's own team invite, never people who joined by link" do
    other = @tenant.org_units.create!(name: "Agadir", unit_type: "store", parent: @brand.region)
    sign_in(@brand.store_user)
    get store_access_path(other)
    assert_redirected_to app_root_path
    post store_access_links_path(other), params: { kind: "personal", first_name: "Intrus" }
    assert_redirected_to app_root_path
    assert_equal 0, @tenant.store_access_links.count

    delete logout_path
    _link, token = StoreAccessLink.issue!(tenant: @tenant, store: @store, by: @brand.hq, kind: "personal", first_name: "Nadia")
    post redeem_join_path(token)
    get store_access_path(@store)
    assert_redirected_to app_root_path
  end

  test "a revoked or expired link opens nothing" do
    revoked, revoked_token = StoreAccessLink.issue!(tenant: @tenant, store: @store, by: @brand.hq, kind: "personal", first_name: "Ali")
    revoked.revoke!
    get join_path(revoked_token)
    assert_response :not_found

    _expired, expired_token = StoreAccessLink.issue!(tenant: @tenant, store: @store, by: @brand.hq, kind: "personal", first_name: "Omar")
    travel 73.hours do
      get join_path(expired_token)
      assert_response :not_found
    end

    get join_path("not-a-real-token-but-long-enough")
    assert_response :not_found
  end

  private

  def extract_token
    response.body[%r{/join/([A-Za-z0-9_-]{20,})}, 1].tap { |token| assert token, "join link missing" }
  end
end

require "test_helper"

class LoginThrottleTest < ActionDispatch::IntegrationTest
  setup do
    host! "localhost"
    @brand = build_brand("atlas-throttle")
    SessionsController.login_attempts_store = ActiveSupport::Cache::MemoryStore.new
  end

  teardown do
    SessionsController.login_attempts_store = nil
  end

  test "repeated wrong passwords lock the account for a while, even with the right password" do
    SessionsController::LOGIN_FAILURES_PER_EMAIL.times do
      post login_path, params: credentials.merge(password: "wrong")
      assert_response :unprocessable_entity
    end

    post login_path, params: credentials
    assert_response :too_many_requests
    assert_select "p, [role=alert], .flash", text: I18n.t("auth.too_many_attempts", locale: :fr)

    get app_root_path
    assert_redirected_to login_path
  end

  test "successful sign-ins do not count toward the limit" do
    (SessionsController::LOGIN_FAILURES_PER_EMAIL + 2).times do
      post login_path, params: credentials
      assert_redirected_to app_root_path
      delete logout_path
    end
  end

  test "one address cannot spray guesses across many accounts" do
    SessionsController::LOGIN_FAILURES_PER_IP.times do |i|
      post login_path, params: credentials.merge(email: "nobody-#{i}@example.test", password: "wrong")
    end

    post login_path, params: credentials
    assert_response :too_many_requests
  end

  private

  def credentials
    { tenant_slug: @brand.tenant.slug, email: @brand.hq.email, password: "password" }
  end
end

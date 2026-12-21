require "test_helper"

# Demo data shares one password that is written in this public repository,
# so production must never get it by accident.
class DemoSeedGuardTest < ActiveSupport::TestCase
  PRODUCTION = ActiveSupport::EnvironmentInquirer.new("production")

  test "db/seeds.rb does nothing in production unless explicitly allowed" do
    tenant = create_tenant("Keep Me", "keep-me")

    out, = capture_io do
      Rails.stub(:env, PRODUCTION) { load Rails.root.join("db/seeds.rb").to_s }
    end

    assert_match "Skipping demo seeds", out
    assert Tenant.exists?(tenant.id)
    assert_not User.exists?(email: "admin@vazivo.test")
  end

  test "the sales demo creates no platform admin in production without a chosen password" do
    with_env("SALES_DEMO_ADMIN_PASSWORD" => nil) do
      Rails.stub(:env, PRODUCTION) { assert_nil SalesDemoSeeder.platform_admin_password }
    end

    with_env("SALES_DEMO_ADMIN_PASSWORD" => "chosen-elsewhere") do
      Rails.stub(:env, PRODUCTION) { assert_equal "chosen-elsewhere", SalesDemoSeeder.platform_admin_password }
    end
  end

  private

  def with_env(values)
    previous = values.keys.index_with { |key| ENV[key] }
    values.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    yield
  ensure
    previous.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end
end

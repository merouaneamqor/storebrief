# Capybara 3.40 ends every browser test by asking Chrome to clear storage for
# the origin "*". Chrome 158 rejects "*" ("* is not a valid URL"), so every
# system test and @javascript scenario errors on reset. Clear the app's own
# origin instead, which is the only one these tests write to.
begin
  require "capybara/selenium/driver"
rescue LoadError
  # Selenium is not loaded in this run; nothing to patch.
end

module ChromeStorageResetFix
  private

  def execute_cdp(cmd, params = {})
    super
  rescue Selenium::WebDriver::Error::InvalidArgumentError
    raise unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

    chrome_storage_origins.each { |origin| super(cmd, params.merge(origin: origin)) }
  end

  def chrome_storage_origins
    urls = [ Capybara.app_host, Capybara.current_session.server&.base_url ].compact
    urls.map { |url| URI(url).then { |uri| "#{uri.scheme}://#{uri.host}#{":#{uri.port}" unless uri.port == uri.default_port}" } }.uniq
  end
end

if defined?(Capybara::Selenium::Driver::ChromeDriver)
  Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeStorageResetFix)
end

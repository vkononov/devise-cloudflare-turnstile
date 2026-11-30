require 'test_helper'
require 'support/turnstile_system_helpers'
require 'support/devise_system_helpers'
require 'capybara/selenium/driver'

# Chrome 158 rejects how Capybara clears browser data between tests, so clear the cookies another way.
# TODO: Remove once Capybara ships a fix for teamcapybara/capybara#2865 (tracked in #37).
Capybara::Selenium::Driver::ChromeDriver.prepend(Module.new do
  def reset!
    super
  rescue Selenium::WebDriver::Error::InvalidArgumentError
    delete_all_cookies
  end
end)

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  include TurnstileSystemHelpers
  include DeviseSystemHelpers

  BROWSER = ENV.fetch('BROWSER', 'chrome').to_sym

  driven_by :selenium, using: :"headless_#{BROWSER}", screen_size: [1400, 1400]
end

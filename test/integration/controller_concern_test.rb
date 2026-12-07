require 'test_helper'

class ControllerConcernRequestTest < ActionDispatch::IntegrationTest # rubocop:disable Metrics/ClassLength
  include TurnstileRequestHelpers

  def setup
    DummyResource.clean_up_calls = 0
    HostCallbackController.authenticated = nil
  end

  def test_new_marks_the_page_and_emits_turnstile_head_tags
    get '/concern/new'

    assert_response :success
    assert_includes @response.body, 'marked:true'
    assert_includes @response.body, 'name="cf-turnstile-site-key"'
    assert_includes @response.body, 'cloudflare_turnstile_helper'
    assert_includes @response.body, 'devise_cloudflare_turnstile'
  end

  def test_edit_does_not_mark_the_page
    get '/concern/edit'

    assert_response :success
    refute_includes @response.body, 'marked:true'
    refute_includes @response.body, 'cf-turnstile-site-key'
  end

  def test_controller_without_create_action_does_not_raise
    get '/omniauth_like'

    assert_response :success
    assert_equal 'ok', @response.body
  end

  def test_create_is_verified
    with_secret('') do
      assert_raises(Cloudflare::Turnstile::Rails::ConfigurationError) do
        post '/concern'
      end
    end
  end

  def test_new_is_not_verified
    with_secret('') do
      get '/concern/new'

      assert_response :success
    end
  end

  # Turnstile passes and the action re-renders (e.g. Devise validation errors).
  # The create marker must keep meta/scripts in the response for Turbo head merges.
  def test_successful_turnstile_create_still_emits_head_tags
    stub_verification(success: true) do
      post '/concern'

      assert_response :success
      assert_includes @response.body, 'name="cf-turnstile-site-key"'
      assert_includes @response.body, 'cloudflare_turnstile_helper'
      assert_includes @response.body, 'devise_cloudflare_turnstile'
    end
  end

  def test_failed_turnstile_re_renders_new_with_flash_and_head_tags
    stub_verification(success: false) do
      post '/concern'

      assert_response :unprocessable_entity
      assert_includes @response.body, 'marked:true'
      assert_match(/alert:We could not verify that you/, @response.body)
      assert_includes @response.body, 'pwdlen:true'
      assert_includes @response.body, 'name="cf-turnstile-site-key"'
      assert_includes @response.body, 'devise_cloudflare_turnstile'
      assert_operator DummyResource.clean_up_calls, :>=, 1
    end
  end

  def test_failed_turnstile_leaves_the_resource_errors_alone
    stub_verification(success: false) do
      post '/concern'

      assert_response :unprocessable_entity
      assert_match(/alert:We could not verify that you/, @response.body)
      assert_includes @response.body, 'errors:|'
      assert_equal 1, @response.body.scan('We could not verify that you').size
    end
  end

  def test_failed_turnstile_does_not_repeat_the_alert_on_the_next_page
    stub_verification(success: false) do
      post '/concern'

      assert_match(/alert:We could not verify that you/, @response.body)
    end

    get '/concern/new'

    assert_response :success
    assert_includes @response.body, 'alert:|'
  end

  def test_failed_turnstile_preserves_submitted_values_except_password_family
    submitted = {
      email: 'keep@example.com', name: 'Ada',
      password: 'topsecret', password_confirmation: 'topsecret', current_password: 'topsecret'
    }

    stub_verification(success: false) do
      post '/concern', params: { dummy_resource: submitted }

      assert_response :unprocessable_entity
      assert_select '#dummy_resource_email[value=?]', 'keep@example.com'
      assert_select 'input[type=text][value=?]', 'Ada'
      assert_includes @response.body, 'email:|name:|pwd:|pwdconf:|curpwd:|'
      refute_includes @response.body, 'topsecret'
    end
  end

  def test_failed_turnstile_ignores_non_scalar_and_unknown_fields
    submitted = { email: 'ok@example.com', name: { nested: 'x' }, roles: %w[a b], nickname: 'no-setter', admin: '1' }

    stub_verification(success: false) do
      post '/concern', params: { dummy_resource: submitted }

      assert_response :unprocessable_entity
      assert_select 'input[type=email][value=?]', 'ok@example.com'
      assert_includes @response.body, 'name:|'
    end
  end

  def test_rejected_input_is_escaped_and_phone_is_restored
    submitted = { name: '"><script>alert(1)</script>', phone: '+1 204 555 0123', email: 'posted@example.com',
                  admin: '1' }

    stub_verification(success: false) do
      post '/concern', params: { dummy_resource: submitted }

      assert_response :unprocessable_entity
      assert_select 'input[type=text][name="dummy_resource[name]"][value=?]', submitted[:name]
      assert_select 'textarea', text: submitted[:name]
      assert_select 'input[type=tel][value=?]', submitted[:phone]
      assert_select 'script:not([src])', count: 0
    end
  end

  def test_rejected_input_keeps_tokens_and_verification_codes_out_of_the_response
    submitted = { reset_token: 'secret-token', otp_attempt: '123456', verification_code: '234567',
                  mfa_code: '345678', verification: '654321' }

    stub_verification(success: false) do
      post '/concern', params: { dummy_resource: submitted }

      assert_response :unprocessable_entity
      submitted.each_value { |value| refute_includes @response.body, value }
    end
  end

  def test_rejected_input_uses_the_form_body_when_the_query_repeats_the_resource
    stub_verification(success: false) do
      post '/concern?dummy_resource%5Bemail%5D=query%40example.com',
           params: { dummy_resource: { email: 'posted@example.com' } }

      assert_response :unprocessable_entity
      assert_select '#dummy_resource_email[value=?]', 'posted@example.com'
    end
  end

  def test_rejected_input_preserves_explicit_disabled_and_unrelated_values
    stub_verification(success: false) do
      post '/concern', params: { dummy_resource: { email: 'posted@example.com', name: 'posted' } }

      assert_response :unprocessable_entity
      assert_select '#explicit[value=?]', 'explicit'
      assert_select 'input[type=hidden][value=?]', 'trusted'
      assert_select '#readonly:not([value])'
      assert_select '#disabled:not([value])'
      assert_select '#unrelated[value=?]', 'other@example.com'
    end
  end

  def test_rejected_input_only_refills_fields_for_the_submitted_parameter
    stub_verification(success: false) do
      post '/concern', params: { dummy_resource: { email: 'posted@example.com' } }

      assert_response :unprocessable_entity
      assert_select '#direct[value=?]', 'posted@example.com'
      assert_select '#renamed:not([value])'
      assert_select '#indexed:not([value])'
      assert_select '#other-scope:not([value])'
    end
  end

  def test_successful_verification_leaves_model_values_in_control_of_the_form
    stub_verification(success: true) do
      post '/concern', params: { dummy_resource: { email: 'posted@example.com' } }

      assert_response :success
      assert_select 'input[type=email][value=?]', 'model@example.com'
      refute_includes @response.body, 'posted@example.com'
    end
  end

  def test_failed_turnstile_with_a_non_hash_resource_param_still_rejects
    stub_verification(success: false) do
      post '/concern', params: { dummy_resource: 'not-a-hash' }

      assert_response :unprocessable_entity
      assert_match(/alert:We could not verify that you/, @response.body)
    end
  end

  def test_failed_turnstile_on_update_re_renders_edit
    stub_verification(success: false) do
      patch '/concern'

      assert_response :unprocessable_entity
      assert_includes @response.body, 'marked:true'
      assert_includes @response.body, 'action:edit'
      assert_match(/alert:We could not verify that you/, @response.body)
      assert_includes @response.body, 'name="cf-turnstile-site-key"'
    end
  end

  def test_failed_turnstile_on_update_preserves_submitted_values
    stub_verification(success: false) do
      patch '/concern', params: {
        dummy_resource: { email: 'edit@example.com', current_password: 'oldsecret' }
      }

      assert_response :unprocessable_entity
      assert_includes @response.body, 'action:edit'
      assert_select 'input[type=email][value=?]', 'edit@example.com'
      refute_includes @response.body, 'oldsecret'
    end
  end

  def test_config_skip_action_suppresses_verification
    with_devise_skip(concern_test: :create) do
      with_secret('') do
        post '/concern'

        assert_response :success
      end
    end
  end

  def test_config_skip_action_suppresses_page_marker
    with_devise_skip(concern_test: :new) do
      get '/concern/new'

      assert_response :success
      refute_includes @response.body, 'marked:true'
    end
  end

  def test_macro_skip_all_suppresses_marker_and_verification
    with_secret('') do
      get '/skip_all/new'

      assert_response :success
      refute_includes @response.body, 'cf-turnstile-site-key'

      post '/skip_all'

      assert_response :success
    end
  end

  def test_macro_skip_only_create_leaves_other_actions_protected
    with_secret('') do
      get '/skip_only/new'

      assert_response :success
      assert_includes @response.body, 'cf-turnstile-site-key'

      post '/skip_only'

      assert_response :success
    end
  end

  def test_macro_skip_except_create_still_verifies_create
    get '/skip_except/new'

    assert_response :success
    refute_includes @response.body, 'cf-turnstile-site-key'

    with_secret('') do
      assert_raises(Cloudflare::Turnstile::Rails::ConfigurationError) do
        post '/skip_except'
      end
    end
  end

  def test_macro_skip_rules_combine_across_calls
    with_secret('') do
      get '/skip_combined/new'

      assert_response :success
      refute_includes @response.body, 'cf-turnstile-site-key'

      post '/skip_combined'

      assert_response :success

      assert_raises(Cloudflare::Turnstile::Rails::ConfigurationError) do
        patch '/skip_combined'
      end
    end
  end

  def test_config_skip_and_macro_skip_both_apply
    with_devise_skip(skip_only_create: :new) do
      with_secret('') do
        get '/skip_only/new'

        assert_response :success
        refute_includes @response.body, 'cf-turnstile-site-key'

        post '/skip_only'

        assert_response :success
      end
    end
  end

  def test_failed_turnstile_revokes_params_authentication_before_host_callbacks
    stub_verification(success: false) do
      post '/host_callback'

      assert_response :unprocessable_entity
      assert_match(/alert:We could not verify that you/, @response.body)
      refute HostCallbackController.authenticated,
             'a host before_action could still authenticate from the posted credentials'
    end
  end

  def test_successful_turnstile_leaves_params_authentication_in_place
    stub_verification(success: true) do
      post '/host_callback'

      assert_response :success
      assert_equal 'ok', @response.body
      assert HostCallbackController.authenticated
    end
  end

  def test_verify_options_are_forwarded_to_verification
    captured = capture_turnstile_verify_args { post '/verify_options' }

    assert_equal '9.9.9.9', captured[:remoteip]
  end
end

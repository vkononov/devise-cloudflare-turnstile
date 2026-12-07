require 'json'

module Devise
  module Cloudflare
    module Turnstile
      module ViewHelpers
        %i[
          text_field email_field telephone_field phone_field url_field search_field number_field text_area textarea
        ].each do |helper|
          define_method(helper) do |object_name, method, options = {}|
            value = turnstile_field_value(object_name, method, options)
            options = options.merge(value: value) unless value.nil?
            super(object_name, method, options)
          end
        end

        def devise_turnstile_meta_tag
          return unless devise_turnstile_protected?

          site_key = ::Cloudflare::Turnstile::Rails.configuration.site_key
          return if site_key.nil? || site_key.empty?

          # Use the positional tag(name, options) form for Rails 5.0 compatibility
          # (tag.meta builder API arrived in Rails 5.1). Pass options as a Hash
          # so Ruby 3 keyword separation does not break Rails 5.0's arity.
          safe_join(
            [
              tag(:meta, { name: 'cf-turnstile-site-key', content: site_key }),
              devise_turnstile_default_data_meta_tag
            ].compact,
            "\n"
          )
        end

        def devise_turnstile_scripts
          return unless devise_turnstile_protected?

          nonce = content_security_policy_nonce if respond_to?(:content_security_policy_nonce)

          safe_join(
            [
              cloudflare_turnstile_loader(nonce),
              cloudflare_turnstile_injector(nonce)
            ],
            "\n"
          )
        end

        private

        def turnstile_field_value(object_name, method, options)
          return unless @_turnstile_rejected_params
          return unless turnstile_rejected_object?(object_name, options)

          field = method.to_s.delete_suffix('?')
          attributes = options.stringify_keys
          return unless turnstile_submitted_field?(field, attributes)
          return if turnstile_excluded_field?(field, attributes)

          value = @_turnstile_rejected_params[field]
          value if value.is_a?(String) || value.is_a?(Numeric)
        end

        def turnstile_rejected_object?(object_name, options)
          return false unless @_turnstile_rejected_resource && object_name.to_s == @_turnstile_rejected_scope

          object = options[:object] || instance_variable_get("@#{@_turnstile_rejected_scope}")
          object.equal?(@_turnstile_rejected_resource)
        end

        def turnstile_submitted_field?(field, options)
          if options.key?('name')
            options['name'] == "#{@_turnstile_rejected_scope}[#{field}]"
          else
            !options.key?('index') && !options['multiple']
          end
        end

        def turnstile_excluded_field?(field, options)
          options.key?('value') || options['disabled'] || options['readonly'] ||
            turnstile_sensitive_field?(field) ||
            (options['autocomplete'].to_s.downcase.split & %w[current-password new-password one-time-code]).any? ||
            turnstile_nontext_field?(options)
        end

        def turnstile_sensitive_field?(field)
          field.underscore.match?(/password | token | secret | passcode | (?:\A|_)(?:[ht]?otp|pin(?:_|\z)) |
            (?:verification|auth(?:entication)?|confirmation|recovery|backup|security|mfa|2fa|two_factor)_?code
          /x)
        end

        def turnstile_nontext_field?(options)
          options['type'] && !%w[text email tel url search number].include?(options['type'].to_s.downcase)
        end

        def devise_turnstile_protected?
          @_devise_turnstile_protected
        end

        # Emits the configured default data attributes so the injector can apply
        # them to auto-injected widgets. Procs are evaluated at render time,
        # matching cloudflare-turnstile-rails' cloudflare_turnstile_tag behavior.
        def devise_turnstile_default_data_meta_tag
          data = ::Cloudflare::Turnstile::Rails.configuration.default_data || {}
          resolved = data.each_with_object({}) do |(key, value), memo|
            memo[key] = value.respond_to?(:call) ? value.call : value
          end
          return if resolved.empty?

          tag(:meta, { name: 'cf-turnstile-default-data', content: JSON.generate(resolved) })
        end

        # Loads the cloudflare-turnstile-rails runtime, which fetches the
        # Cloudflare script and renders/re-renders every ".cf-turnstile" widget
        # (including CSP nonce and Turbo handling).
        def cloudflare_turnstile_loader(nonce)
          # Pass options as a Hash so Ruby 3 keyword separation works with
          # Rails 5.0's javascript_include_tag(*sources) signature.
          javascript_include_tag(
            'cloudflare_turnstile_helper',
            {
              async: true,
              defer: true,
              nonce: nonce,
              data: { 'script-url': ::Cloudflare::Turnstile::Rails.configuration.script_url }
            }
          )
        end

        # Injects a ".cf-turnstile" widget into every Devise form so no view
        # changes are required; rendering is delegated to the runtime above.
        def cloudflare_turnstile_injector(nonce)
          javascript_include_tag(
            'devise_cloudflare_turnstile',
            {
              defer: true,
              nonce: nonce
            }
          )
        end
      end
    end
  end
end

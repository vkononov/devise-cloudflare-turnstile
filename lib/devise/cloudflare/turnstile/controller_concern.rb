module Devise
  module Cloudflare
    module Turnstile
      module ControllerConcern
        extend ActiveSupport::Concern

        included do
          # class_attribute's `default:` keyword arrived in Rails 5.2, so set it
          # explicitly to keep Rails 5.0/5.1 compatibility.
          class_attribute :_turnstile_skip_rules, instance_accessor: false
          self._turnstile_skip_rules = []

          prepend_before_action :prevalidate_cloudflare_turnstile!, if: :turnstile_verify_action?
          before_action :verify_cloudflare_turnstile!, if: :turnstile_verify_action?
          before_action :set_turnstile_page_marker, if: :turnstile_form_action?
        end

        module ClassMethods
          # Disables Turnstile for this controller.
          #
          #   skip_turnstile                 # every action
          #   skip_turnstile only: :create   # a subset
          #   skip_turnstile except: :new    # everything but a subset
          def skip_turnstile(only: nil, except: nil)
            self._turnstile_skip_rules += [{
              only: Array(only).map(&:to_s),
              except: Array(except).map(&:to_s)
            }]
          end
        end

        private

        # Runs ahead of the application's own filters, since any filter that
        # reads the signed-in user lets Warden authenticate from the posted
        # credentials. verify_cloudflare_turnstile! still renders the failure.
        def prevalidate_cloudflare_turnstile!
          return unless turnstile_devise_resource?
          return if turnstile_skipped?
          return if turnstile_verified?

          revoke_params_authentication!
        end

        def verify_cloudflare_turnstile!
          return if turnstile_skipped?
          return if turnstile_verified?

          revoke_params_authentication!
          remember_turnstile_submission
          clean_up_passwords(resource) if respond_to?(:clean_up_passwords, true)
          set_minimum_password_length if respond_to?(:set_minimum_password_length, true)
          set_turnstile_page_marker
          render turnstile_failure_action, status: :unprocessable_entity
        end

        def remember_turnstile_submission
          return unless respond_to?(:resource_name, true)

          scope = resource_name.to_s
          submitted = request.request_parameters[scope]
          return unless submitted.is_a?(Hash)

          @_turnstile_rejected_scope = scope
          @_turnstile_rejected_params = submitted
          @_turnstile_rejected_resource = resource
        end

        # Memoised because Cloudflare tokens are single use, so the early check
        # and a direct verify_cloudflare_turnstile! call verify only once.
        def turnstile_verified?
          return @_turnstile_verified unless @_turnstile_verified.nil?

          self.resource ||= resource_class.new
          # No model is passed, so the failure stays out of resource.errors and is
          # reported through the flash, scoped to the render that follows.
          @_turnstile_verified = valid_turnstile?(flash: :now, **turnstile_verify_options)
        end

        # Devise asserts the mapping in its own prepended callback, which runs
        # after ours. Standing down without one keeps its clearer error.
        def turnstile_devise_resource?
          !respond_to?(:devise_mapping, true) || !devise_mapping.nil?
        end

        # Devise's sessions#create marks the request eligible for authentication
        # from the posted credentials, and publishes no constant for the key.
        def revoke_params_authentication!
          request.env.delete('devise.allow_params_authentication')
        end

        # Extra siteverify parameters forwarded to valid_turnstile?. Override in a
        # custom Devise controller to add e.g. remoteip: request.remote_ip.
        def turnstile_verify_options
          {}
        end

        def set_turnstile_page_marker
          @_devise_turnstile_protected = true
        end

        # Verify only on create. Kept as a predicate rather than `only: :create`
        # so the callback is skipped cleanly on controllers without a create
        # action instead of raising.
        def turnstile_verify_action?
          action_name == 'create'
        end

        # The widget shows on the create forms (`new`) and on `create` itself, so
        # a failed submission that re-renders still emits the meta tag and scripts
        # that Turbo needs. Edit/update pages are excluded because only `create`
        # is verified.
        def turnstile_form_action?
          return false if turnstile_skipped?

          action_name.in?(%w[new create])
        end

        def turnstile_skipped?
          return true if ::Cloudflare::Turnstile::Rails.configuration.skipped?(controller_name, action_name)

          self.class._turnstile_skip_rules.any? { |rule| turnstile_rule_matches?(rule) }
        end

        def turnstile_rule_matches?(rule)
          return false if rule[:except].include?(action_name)
          return true if rule[:only].empty?

          rule[:only].include?(action_name)
        end

        def turnstile_failure_action
          action_name.in?(%w[create]) ? :new : :edit
        end
      end
    end
  end
end

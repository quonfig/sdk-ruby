# frozen_string_literal: true

module Quonfig
  # Secret reader dispatch (qf2 spec 8): a `qf2:` value goes to Qf2, anything
  # else to Qf1, which reads `qf1:` and reports every other string as before
  # (unsupported_version for a later `qf<N>:`, malformed otherwise). Both
  # share one parse of the keyset env var.
  #
  # @api private
  module Secrets
    module_function

    def decrypt(value, env = ENV)
      if value.is_a?(String) && value.b.start_with?('qf2:')
        Quonfig::Qf2.decrypt(value, env)
      else
        Quonfig::Qf1.decrypt(value, env)
      end
    end
  end
end

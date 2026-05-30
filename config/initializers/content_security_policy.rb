# Baseline CSP. Adjust as needed if introducing external stylesheet/script
# hosts; keeping it restrictive reduces XSS impact (the icon helper previously
# passed unescaped css_class into raw SVG output — locked down, but CSP adds
# a defence in depth layer).
Rails.application.configure do
  config.content_security_policy do |policy|
    policy.default_src :self
    policy.base_uri    :self
    policy.font_src    :self, :data
    policy.img_src     :self, :data, :blob, :https
    policy.object_src  :none
    policy.frame_ancestors :none
    policy.script_src  :self
    # No 'unsafe_inline': Tailwind is an external stylesheet (covered by :self),
    # the app uses no inline style="" attributes, and Turbo Drive's injected
    # progress-bar <style> picks up the per-request nonce below (Turbo reads the
    # csp-nonce <meta> emitted by csp_meta_tag). CSSOM writes like
    # element.style.display are not CSP-governed, so JS toggling still works.
    policy.style_src   :self
    policy.connect_src :self
  end

  config.content_security_policy_nonce_generator = ->(request) { SecureRandom.base64(16) }
  config.content_security_policy_nonce_directives = %w[script-src style-src]
end

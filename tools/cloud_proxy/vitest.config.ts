import { cloudflareTest } from "@cloudflare/vitest-pool-workers";
import { defineConfig } from "vitest/config";

export default defineConfig({
  plugins: [
    cloudflareTest({
      wrangler: { configPath: "./wrangler.jsonc" },
      // The tests pass in their own AI binding. The real one needs an account.
      remoteBindings: false,
      miniflare: {
        // Last runtime bundled by vitest-pool-workers.
        compatibilityDate: "2026-08-15",
        ratelimits: {
          REST_LIMIT: { namespace_id: "1001", simple: { limit: 5, period: 60 } },
          SOCKET_LIMIT: { namespace_id: "1002", simple: { limit: 1, period: 60 } },
        },
        bindings: {
          APP_TOKENS: "test-old-token, test-app-token",
          FIREWORKS_API_KEY: "test-fireworks-key",
          SARVAM_API_KEY: "test-sarvam-key",
        },
      },
    }),
  ],
});

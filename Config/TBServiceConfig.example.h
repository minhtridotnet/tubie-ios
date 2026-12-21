/* Optional private configuration for TBAccount.m.
 * Copy to TBServiceConfig.h for a private build and fill in authorized values.
 * Empty values compile cleanly. Never commit or distribute configured values:
 * defaults compiled into the application can be extracted from its binary.
 */
#ifndef TB_SERVICE_CONFIG_H
#define TB_SERVICE_CONFIG_H

/* OAuth client ID for the built-in YouTube TV device-code flow. */
#define TB_CONFIG_CLIENT_ID @""

/* OAuth client secret belonging to that same client ID. For a custom Google
 * limited-input OAuth client, enter both the ID and secret in Settings > Account. */
#define TB_CONFIG_CLIENT_SECRET @""

/* InnerTube API key for the optional TV device-code QR image (mdx/handoff).
 * Leave empty to use the device code without the QR image. */
#define TB_CONFIG_INNERTUBE_KEY @""

#endif /* TB_SERVICE_CONFIG_H */

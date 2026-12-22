// Copyright (c) Microsoft Corporation.
// Licensed under the MIT License.

using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Protocols;
using Microsoft.IdentityModel.Protocols.OpenIdConnect;
using Microsoft.IdentityModel.Tokens;
using Microsoft.Net.Http.Headers;

namespace Tyger.ControlPlane.AccessControl;

internal static class SigningKeyRefresh
{
    private const int MaxAttempts = 10;
    private static readonly TimeSpan s_delay = TimeSpan.FromMilliseconds(200);

    /// <summary>
    /// Signing keys are refreshed in the background, so the request that triggers a refresh would be rejected.
    /// If the token's key is not cached, this waits briefly for it to arrive. It does not accept or reject the token.
    /// Requests whose keys are cached are not delayed.
    /// </summary>
    public static async Task WaitForSigningKey(MessageReceivedContext context)
    {
        string? authorization = context.Request.Headers[HeaderNames.Authorization];
        if (context.Options.ConfigurationManager is not { } configurationManager ||
            string.IsNullOrEmpty(authorization) ||
            !authorization.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase))
        {
            return;
        }

        // Until a token has been validated, leave the initial download to token validation.
        if (configurationManager is BaseConfigurationManager { LastKnownGoodConfiguration: null })
        {
            return;
        }

        var logger = context.HttpContext.RequestServices.GetRequiredService<ILoggerFactory>().CreateLogger(typeof(SigningKeyRefresh).FullName!);
        CancellationToken cancellationToken = context.HttpContext.RequestAborted;
        try
        {
            string keyId = new JsonWebTokenHandler().ReadJsonWebToken(authorization["Bearer ".Length..].Trim()).Kid;
            if (string.IsNullOrEmpty(keyId) || await IsKeyCached(configurationManager, keyId, cancellationToken))
            {
                return;
            }

            logger.WaitingForSigningKey("the server");
            configurationManager.RequestRefresh();
            for (int i = 0; i < MaxAttempts; i++)
            {
                await Task.Delay(s_delay, cancellationToken);
                if (await IsKeyCached(configurationManager, keyId, cancellationToken))
                {
                    return;
                }
            }
        }
        catch (Exception e)
        {
            // Leave malformed tokens, unavailable keys and aborted requests to token validation.
            logger.SigningKeyLookupFailed(e);
        }
    }

    private static async Task<bool> IsKeyCached(IConfigurationManager<OpenIdConnectConfiguration> configurationManager, string keyId, CancellationToken cancellationToken)
    {
        var configuration = await configurationManager.GetConfigurationAsync(cancellationToken);
        return configuration.SigningKeys.Any(k => k.KeyId == keyId);
    }
}

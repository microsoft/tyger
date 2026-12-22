// Copyright (c) Microsoft Corporation.
// Licensed under the MIT License.

namespace Tyger.ControlPlane.AccessControl;

public static partial class LogingExtensions
{
    [LoggerMessage(LogLevel.Critical, "Missing authorization specification on {endpointDisplayName}")]
    public static partial void AuthorizationNotSpecifiedOnEndpoint(this ILogger logger, string endpointDisplayName);

    [LoggerMessage(LogLevel.Information, "The signing key of a token was not found by {component}. Waiting for its keys to refresh.")]
    public static partial void WaitingForSigningKey(this ILogger logger, string component);

    [LoggerMessage(LogLevel.Debug, "Unable to look up the signing key of a token.")]
    public static partial void SigningKeyLookupFailed(this ILogger logger, Exception exception);

    [LoggerMessage(LogLevel.Information, "MISE authentication denied: {reason}")]
    public static partial void MiseAuthentationDenied(this ILogger logger, string reason);
}

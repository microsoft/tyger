// Copyright (c) Microsoft Corporation.
// Licensed under the MIT License.

using System.Net;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.Net.Http.Headers;

namespace Tyger.ControlPlane.AccessControl;

/// <summary>
/// Calls into a sidecar to perform additional authorization checks.
/// Only used on Microsoft internal deployments.
/// </summary>
internal sealed class MiseSidecarClient : IDisposable
{
    private const string SidecarEndpointAddress = "http://localhost:4000/ValidateRequest";
    private const int MaxSignatureKeyRetries = 4;

    // MISE 1.x and 2.x describe a missing signing key differently.
    private static readonly string[] s_signatureKeyNotFoundMarkers = ["SignatureKeyNotFound", "IDX10503"];
    private static readonly TimeSpan s_signatureKeyRetryDelay = TimeSpan.FromMilliseconds(500);

    private readonly HttpClient _httpClient;
    private readonly ILogger<MiseSidecarClient> _logger;

    public MiseSidecarClient(ILogger<MiseSidecarClient> logger)
        : this(logger, new HttpClientHandler())
    {
    }

    internal MiseSidecarClient(ILogger<MiseSidecarClient> logger, HttpMessageHandler handler)
    {
        _httpClient = new HttpClient(handler);
        _logger = logger;
    }

    public async Task ValidateWithMiseSidecar(TokenValidatedContext context)
    {
        for (int attempt = 0; ; attempt++)
        {
            string? denialReason = await GetDenialReason(context);
            if (denialReason is null)
            {
                return;
            }

            // The server has already verified the token's signature, so the sidecar's signing keys are stale.
            // It refreshes them in the background after rejecting the request.
            if (attempt < MaxSignatureKeyRetries && s_signatureKeyNotFoundMarkers.Any(m => denialReason.Contains(m, StringComparison.Ordinal)))
            {
                _logger.WaitingForSigningKey("MISE");
                await Task.Delay(s_signatureKeyRetryDelay, context.HttpContext.RequestAborted);
                continue;
            }

            _logger.MiseAuthentationDenied(denialReason);
            context.Fail(string.IsNullOrEmpty(denialReason) ? "Token validation failed." : denialReason);
            return;
        }
    }

    private async Task<string?> GetDenialReason(TokenValidatedContext context)
    {
        var originalRequest = context.HttpContext.Request;
        string originalUri = $"{originalRequest.Scheme}://{originalRequest.Host}{originalRequest.Path}{originalRequest.QueryString}";
        string originalMethod = originalRequest.Method;
        string originalIp = context.HttpContext.Connection.RemoteIpAddress?.ToString() ?? string.Empty;
        string originalAuthHeader = originalRequest.Headers[HeaderNames.Authorization].ToString() ?? string.Empty;

        using var request = new HttpRequestMessage(HttpMethod.Post, SidecarEndpointAddress);

        request.Headers.TryAddWithoutValidation("Original-Uri", originalUri);
        request.Headers.TryAddWithoutValidation("Original-Method", originalMethod);
        request.Headers.TryAddWithoutValidation("X-Forwarded-For", originalIp);
        request.Headers.TryAddWithoutValidation("Authorization", originalAuthHeader);

        using var response = await _httpClient.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, context.HttpContext.RequestAborted);

        if (response.StatusCode == HttpStatusCode.OK)
        {
            return null;
        }

        string errorDescription = string.Empty;
        if (response.Headers.TryGetValues("Error-Description", out var errorDescVals))
        {
            errorDescription = string.Join("; ", errorDescVals);
        }

        if (response.StatusCode == HttpStatusCode.Unauthorized)
        {
            return errorDescription;
        }

        throw new InvalidOperationException($"MISE sidecar returned unexpected status code: {(int)response.StatusCode} with error description: {errorDescription}");
    }

    public void Dispose()
    {
        _httpClient.Dispose();
    }
}

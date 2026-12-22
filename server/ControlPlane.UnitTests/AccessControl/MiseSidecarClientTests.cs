// Copyright (c) Microsoft Corporation.
// Licensed under the MIT License.

using System.Net;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Logging.Abstractions;
using Shouldly;
using Tyger.ControlPlane.AccessControl;
using Xunit;

namespace Tyger.ControlPlane.UnitTests.AccessControl;

public class MiseSidecarClientTests
{
    [Theory]
    [InlineData("SignatureKeyNotFound")]
    [InlineData("IDX10503: Signature validation failed.")]
    public async Task RetriesWhileSidecarRefreshesSigningKeys(string denialReason)
    {
        (var context, int calls) = await Validate(denialReason, null);

        calls.ShouldBe(2);
        context.Result.ShouldBeNull();
    }

    [Fact]
    public async Task FailsWhenSigningKeyIsNeverFound()
    {
        (var context, int calls) = await Validate("SignatureKeyNotFound");

        calls.ShouldBe(5);
        context.Result.ShouldNotBeNull().Failure.ShouldNotBeNull();
    }

    [Fact]
    public async Task DoesNotRetryOtherDenials()
    {
        (var context, int calls) = await Validate("LifetimeValidationFailed", null);

        calls.ShouldBe(1);
        context.Result.ShouldNotBeNull().Failure.ShouldNotBeNull();
    }

    // Each item is the denial reason for one call, or null to accept the token. The last item repeats.
    private static async Task<(TokenValidatedContext Context, int Calls)> Validate(params string?[] denialReasons)
    {
        var handler = new SidecarHandler(denialReasons);
        using var client = new MiseSidecarClient(NullLogger<MiseSidecarClient>.Instance, handler);
        var context = new TokenValidatedContext(
            new DefaultHttpContext(),
            new AuthenticationScheme("test", null, typeof(JwtBearerHandler)),
            new JwtBearerOptions());

        await client.ValidateWithMiseSidecar(context);
        return (context, handler.Calls);
    }

    private sealed class SidecarHandler(string?[] denialReasons) : HttpMessageHandler
    {
        public int Calls { get; private set; }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            string? reason = denialReasons[Math.Min(Calls++, denialReasons.Length - 1)];
            var response = new HttpResponseMessage(reason is null ? HttpStatusCode.OK : HttpStatusCode.Unauthorized);
            if (reason is not null)
            {
                response.Headers.Add("Error-Description", reason);
            }

            return Task.FromResult(response);
        }
    }
}

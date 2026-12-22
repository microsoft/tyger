// Copyright (c) Microsoft Corporation.
// Licensed under the MIT License.

using System.Security.Cryptography;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Protocols;
using Microsoft.IdentityModel.Protocols.OpenIdConnect;
using Microsoft.IdentityModel.Tokens;
using NSubstitute;
using Shouldly;
using Tyger.ControlPlane.AccessControl;
using Xunit;

namespace Tyger.ControlPlane.UnitTests.AccessControl;

public sealed class SigningKeyRefreshTests : IDisposable
{
    private readonly RSA _rsa = RSA.Create(2048);
    private readonly IConfigurationManager<OpenIdConnectConfiguration> _configurationManager = Substitute.For<IConfigurationManager<OpenIdConnectConfiguration>>();

    [Fact]
    public async Task WaitsForNewKey()
    {
        _configurationManager.GetConfigurationAsync(default).ReturnsForAnyArgs(Keys("old"), Keys("old"), Keys("old", "new"));

        (await Run(CreateToken("new"))).ShouldBeNull();

        _configurationManager.Received(1).RequestRefresh();
        await _configurationManager.ReceivedWithAnyArgs(3).GetConfigurationAsync(default);
    }

    [Fact]
    public async Task DoesNotDelayCachedKey()
    {
        _configurationManager.GetConfigurationAsync(default).ReturnsForAnyArgs(Keys("old"));

        (await Run(CreateToken("old"))).ShouldBeNull();

        _configurationManager.DidNotReceive().RequestRefresh();
        await _configurationManager.ReceivedWithAnyArgs(1).GetConfigurationAsync(default);
    }

    [Theory]
    [InlineData("not-a-token")]
    [InlineData("a.b.c")]
    public async Task LeavesMalformedTokensToValidation(string token)
    {
        (await Run(token)).ShouldBeNull();

        _configurationManager.DidNotReceive().RequestRefresh();
    }

    public void Dispose() => _rsa.Dispose();

    private async Task<AuthenticateResult?> Run(string token)
    {
        using var services = new ServiceCollection().AddLogging().BuildServiceProvider();
        var httpContext = new DefaultHttpContext { RequestServices = services };
        httpContext.Request.Headers.Authorization = $"Bearer {token}";
        var context = new MessageReceivedContext(
            httpContext,
            new AuthenticationScheme("test", null, typeof(JwtBearerHandler)),
            new JwtBearerOptions { ConfigurationManager = _configurationManager });

        await SigningKeyRefresh.WaitForSigningKey(context);
        return context.Result;
    }

    private string CreateToken(string keyId) => new JsonWebTokenHandler().CreateToken(new SecurityTokenDescriptor
    {
        SigningCredentials = new SigningCredentials(new RsaSecurityKey(_rsa) { KeyId = keyId }, SecurityAlgorithms.RsaSha256)
    });

    private OpenIdConnectConfiguration Keys(params string[] keyIds)
    {
        var configuration = new OpenIdConnectConfiguration();
        foreach (string keyId in keyIds)
        {
            configuration.SigningKeys.Add(new RsaSecurityKey(_rsa) { KeyId = keyId });
        }

        return configuration;
    }
}

using Azure.Data.Tables;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using OpenTelemetry;

namespace LadyRanias.App.Components.Health;

internal sealed class StorageHealthCheck(TableServiceClient tableServiceClient) : IHealthCheck
{
    public async Task<HealthCheckResult> CheckHealthAsync(HealthCheckContext context, CancellationToken cancellationToken)
    {
        // Azure spør hvert minutt. Kallet til Storage spores ikke, så Application Insights ikke fylles med det.
        using var suppress = SuppressInstrumentationScope.Begin();

        try
        {
            await foreach (var _ in tableServiceClient.QueryAsync(maxPerPage: 1, cancellationToken: cancellationToken))
            {
                break;
            }

            return HealthCheckResult.Healthy();
        }
        catch (Exception ex)
        {
            return HealthCheckResult.Unhealthy("Får ikke kontakt med Table Storage", ex);
        }
    }
}

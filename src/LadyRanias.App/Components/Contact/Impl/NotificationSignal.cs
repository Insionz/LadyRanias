using System.Threading.Channels;

namespace LadyRanias.App.Components.Contact.Impl;

/// <summary>
/// Vekker bakgrunnsjobben når en ny kontaktmelding er lagt i køen, så den ikke trenger å spørre køen hele tiden.
///
/// Før spurte jobben Storage hvert 10. sekund, døgnet rundt. Det holdt appen «aktiv» i Azure og kostet penger,
/// for noen få meldinger i måneden. Nå venter den på dette signalet, og spør køen bare av og til som reserve.
/// Det virker fordi appen kjører som én instans (maxReplicas = 1): den som legger i køen, er samme prosess som jobben.
/// </summary>
internal sealed class NotificationSignal
{
    // Plass til ett signal. Kommer det flere før jobben våkner, er ett nok: jobben tømmer hele køen uansett.
    private readonly Channel<bool> _channel = Channel.CreateBounded<bool>(
        new BoundedChannelOptions(1) { FullMode = BoundedChannelFullMode.DropWrite });

    /// <summary>Si fra at det ligger noe nytt i køen.</summary>
    public void Notify() => _channel.Writer.TryWrite(true);

    /// <summary>Vent til noen sier fra, eller til tiden er ute. Hva av det som skjedde, spiller ingen rolle: jobben sjekker køen.</summary>
    public async Task WaitAsync(TimeSpan timeout, TimeProvider timeProvider, CancellationToken cancellationToken)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        var signal = _channel.Reader.ReadAsync(cts.Token).AsTask();
        var delay = Task.Delay(timeout, timeProvider, cts.Token);

        await Task.WhenAny(signal, delay);

        // Avbryt den som tapte. En avbrutt ReadAsync tar ikke signalet, så det ligger klart til neste runde.
        await cts.CancelAsync();
        try { await Task.WhenAll(signal, delay); } catch (OperationCanceledException) { }

        cancellationToken.ThrowIfCancellationRequested();
    }
}

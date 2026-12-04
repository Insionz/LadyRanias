using LadyRanias.App.Components.Contact.Impl;
using Microsoft.Extensions.Time.Testing;

namespace LadyRanias.Tests.ServiceTests.NotificationSignalTests;

[TestClass]
public sealed class NotificationSignalTests
{
    private static readonly TimeSpan Fallback = TimeSpan.FromMinutes(5);
    // Ekte tid: henger noe, feiler testen i stedet for å stå for alltid.
    private static readonly TimeSpan Guard = TimeSpan.FromSeconds(5);

    private readonly FakeTimeProvider _clock = new();
    private readonly NotificationSignal _signal = new();

    [TestMethod]
    public async Task Wait_returns_at_once_when_notified_before()
    {
        _signal.Notify();

        await _signal.WaitAsync(Fallback, _clock, CancellationToken.None).WaitAsync(Guard);
    }

    [TestMethod]
    public async Task Wait_returns_when_notified_while_waiting()
    {
        var wait = _signal.WaitAsync(Fallback, _clock, CancellationToken.None);
        Assert.IsFalse(wait.IsCompleted);

        _signal.Notify();

        await wait.WaitAsync(Guard);
    }

    [TestMethod]
    public async Task Wait_returns_when_the_fallback_time_has_passed()
    {
        var wait = _signal.WaitAsync(Fallback, _clock, CancellationToken.None);
        Assert.IsFalse(wait.IsCompleted);

        _clock.Advance(Fallback);

        await wait.WaitAsync(Guard);
    }

    [TestMethod]
    public async Task A_signal_after_a_timeout_is_not_lost()
    {
        var first = _signal.WaitAsync(Fallback, _clock, CancellationToken.None);
        _clock.Advance(Fallback);
        await first.WaitAsync(Guard);

        _signal.Notify();

        await _signal.WaitAsync(Fallback, _clock, CancellationToken.None).WaitAsync(Guard);
    }

    [TestMethod]
    public async Task Many_signals_wake_once_and_then_it_waits_again()
    {
        _signal.Notify();
        _signal.Notify();
        _signal.Notify();
        await _signal.WaitAsync(Fallback, _clock, CancellationToken.None).WaitAsync(Guard);

        var next = _signal.WaitAsync(Fallback, _clock, CancellationToken.None);
        Assert.IsFalse(next.IsCompleted);
        _clock.Advance(Fallback);
        await next.WaitAsync(Guard);
    }

    [TestMethod]
    public async Task Wait_throws_when_the_app_stops()
    {
        using var cts = new CancellationTokenSource();
        var wait = _signal.WaitAsync(Fallback, _clock, cts.Token);

        await cts.CancelAsync();

        await Assert.ThrowsAsync<OperationCanceledException>(() => wait.WaitAsync(Guard));
    }
}

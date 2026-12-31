using System.Text.Json;
using NUnit.Framework;
using Thmix.Core.Replay;

namespace THMIX.CE.Tests;

[TestFixture]
public sealed class ReplaySimulatorTests
{
    [Test]
    public void AutoModeTicksRegenerateChartAndClaim()
    {
        var midi = ReplayTestData.BuildTwoSecondNoteMidi();
        var header = ReplayTestData.CreateHeader(autoMode: true);
        var events = new[]
        {
            ReplayEvent.State(ReplayStateCodec.Serialize(header.Judge)),
            ReplayEvent.Tick(0.0),
            ReplayEvent.Tick(500.0),
            ReplayEvent.Tick(1000.0),
            ReplayEvent.Tick(1500.0),
            ReplayEvent.Tick(2000.0),
            ReplayEvent.Tick(3000.0),
        };

        var result = ReplaySimulator.Run(midi, header, events);

        Assert.Multiple(() =>
        {
            Assert.That(result.ChartFingerprint,
                Is.EqualTo("9465671e967599341e54876a2d3c62d16af6bff78a5cd74abc0c20c7ac834081"));
            Assert.That(result.ConfigFingerprint,
                Is.EqualTo("5eb92975c6bd5dfb5b016ea801c32efd17be0ed03dcddc8c81c72da8721b6f25"));
            Assert.That(result.Claim.TotalScore, Is.EqualTo(204));
            Assert.That(result.Claim.MaxCombo, Is.EqualTo(2));
            Assert.That(result.Claim.Accuracy, Is.EqualTo(1.0));
            Assert.That(result.Claim.Pp, Is.EqualTo(5.325139299118638).Within(1e-12));
            Assert.That(result.Claim.Rank, Is.EqualTo("Ω"));
            Assert.That(result.Claim.Cleared, Is.True);
            Assert.That(result.Judgments, Has.Count.EqualTo(2));
            Assert.That(result.Claim.Perfect, Is.EqualTo(2));
            Assert.That(result.Claim.TotalNotes, Is.EqualTo(2));
            Assert.That(result.Judgments[0].IsTailJudgment, Is.False);
            Assert.That(result.Judgments[1].IsTailJudgment, Is.True);
            Assert.That(result.Judgments.All(item => item.BlockType == 2), Is.True);
        });
    }

    [Test]
    public void ReplaySimulatorAppliesNearNoteSlideWindowFromGenerationConfig()
    {
        var midi = ReplayTestData.BuildTwoBlockMidi();
        ReplayHeader CreateHeader(float nearNoteSlideWindowSeconds)
        {
            var header = ReplayTestData.CreateHeader(autoMode: false);
            header.Generation.LaneCount = 8;
            header.Generation.MaxTouchCount = 8;
            header.Generation.MaxTouchMoveVelocity = 100000.0f;
            header.Generation.MinTapInterval = 0.0f;
            header.Generation.CooldownSeconds = 0.0f;
            header.Generation.HandModelEnabled = false;
            header.Generation.MinBlockSpacing = 1;
            header.Generation.EnabledIndices = new[] { 0, 1 };
            header.Generation.NearNoteSlideWindowSeconds = nearNoteSlideWindowSeconds;
            return header;
        }
        var baseline = CreateHeader(0.0f);
        var thresholded = CreateHeader(0.5f);

        var baselineChart = ReplaySimulator.GenerateChart(midi, baseline);
        var thresholdedChart = ReplaySimulator.GenerateChart(midi, thresholded);

        Assert.Multiple(() =>
        {
            Assert.That(baselineChart.Types, Is.EqualTo(new[] { 0, 0 }));
            Assert.That(thresholdedChart.Types, Is.EqualTo(new[] { 0, 1 }));
            Assert.That(thresholdedChart.StartsMs, Is.EqualTo(baselineChart.StartsMs));
            Assert.That(thresholdedChart.Lanes, Is.EqualTo(baselineChart.Lanes));
            Assert.That(thresholdedChart.DurationsMs, Is.EqualTo(baselineChart.DurationsMs));
            Assert.That(thresholdedChart.ConfigFingerprint,
                Is.Not.EqualTo(baselineChart.ConfigFingerprint));
        });
    }

    [Test]
    public void GenerateChartThenRunWithChartMatchesRun()
    {
        var midi = ReplayTestData.BuildTwoSecondNoteMidi();
        var header = ReplayTestData.CreateHeader(autoMode: true);
        var events = new[]
        {
            ReplayEvent.State(ReplayStateCodec.Serialize(header.Judge)),
            ReplayEvent.Tick(0.0),
            ReplayEvent.Tick(500.0),
            ReplayEvent.Tick(1000.0),
            ReplayEvent.Tick(1500.0),
            ReplayEvent.Tick(2000.0),
            ReplayEvent.Tick(3000.0),
        };

        var chart = ReplaySimulator.GenerateChart(midi, header);
        var viaChart = ReplaySimulator.RunWithChart(chart, header, events);
        var direct = ReplaySimulator.Run(midi, header, events);

        Assert.Multiple(() =>
        {
            Assert.That(chart.ChartFingerprint, Is.EqualTo(direct.ChartFingerprint));
            Assert.That(chart.ConfigFingerprint, Is.EqualTo(direct.ConfigFingerprint));
            Assert.That(chart.JudgmentCount, Is.EqualTo(direct.Claim.TotalNotes));
            Assert.That(viaChart.ChartFingerprint, Is.EqualTo(direct.ChartFingerprint));
            Assert.That(viaChart.ConfigFingerprint, Is.EqualTo(direct.ConfigFingerprint));
            Assert.That(
                ReplaySimulator.CompareClaim(direct.Claim, viaChart.Claim),
                Is.Empty);
            Assert.That(viaChart.Judgments, Has.Count.EqualTo(direct.Judgments.Count));
        });
    }

    [Test]
    public void RecorderEncodesDecodesAndPassesSimulatorSelfCheck()
    {
        var midi = ReplayTestData.BuildTwoSecondNoteMidi();
        var header = ReplayTestData.CreateHeader(autoMode: false);
        var recorder = new ReplayRecorder();
        recorder.Begin(header);
        recorder.State(ReplayStateCodec.Serialize(header.Judge));
        recorder.Tick(0.0);
        recorder.Key(1, 0, true);
        recorder.Tick(500.0);
        recorder.Touch(9, 0.0f, 0.0f, ReplayTouchPhase.Down);
        recorder.Tick(1000.0);
        recorder.Touch(9, 20.0f, 10.0f, ReplayTouchPhase.Move);
        recorder.Tick(1500.0);
        recorder.Touch(9, 20.0f, 10.0f, ReplayTouchPhase.Up);
        recorder.Tick(2000.0);
        recorder.Key(1, 0, false);

        var expected = ReplaySimulator.Run(
            midi,
            recorder.Recording.Header,
            recorder.Recording.Events);
        recorder.SetClaim(expected.Claim);
        recorder.SetFingerprints(
            expected.ChartFingerprint,
            expected.ConfigFingerprint);
        var diffs = ReplaySimulator.CompareClaim(
            expected.Claim,
            expected.Claim);
        recorder.SetSelfCheck(new ReplayClientSelfCheck
        {
            Ok = diffs.Length == 0,
            Diffs = diffs,
        });

        var encoded = recorder.Finish();
        var decoded = ReplayCodec.Decode(encoded);
        var actual = ReplaySimulator.Run(midi, decoded.Header, decoded.Events);

        Assert.Multiple(() =>
        {
            Assert.That(recorder.IsFinished, Is.True);
            Assert.That(recorder.IsActive, Is.False);
            Assert.That(decoded.Events.Select(item => item.Kind), Is.EqualTo(new[]
            {
                ReplayEventKind.State,
                ReplayEventKind.Tick,
                ReplayEventKind.Key,
                ReplayEventKind.Tick,
                ReplayEventKind.Touch,
                ReplayEventKind.Tick,
                ReplayEventKind.Touch,
                ReplayEventKind.Tick,
                ReplayEventKind.Touch,
                ReplayEventKind.Tick,
                ReplayEventKind.Key,
            }));
            Assert.That(decoded.Header.ClientSelfCheck.Ok, Is.True);
            Assert.That(ReplaySimulator.CompareClaim(decoded.Header.Claim, actual.Claim),
                Is.Empty);
            Assert.That(actual.Claim.TotalScore, Is.EqualTo(204));
            Assert.That(actual.Claim.Perfect, Is.EqualTo(2));
            Assert.That(
                () => recorder.Tick(3000.0),
                Throws.InvalidOperationException);
        });
    }

    [Test]
    public void CompareClaimReportsIndependentScoreAndAccuracyDifferences()
    {
        var expected = new ReplayClaim
        {
            TotalScore = 1000,
            Accuracy = 1.0,
            Pp = 12.5,
            Rank = "Ω",
            Perfect = 10,
            TotalNotes = 10,
            Cleared = true,
        };
        var actual = new ReplayClaim
        {
            TotalScore = 999,
            Accuracy = 0.999,
            Pp = 12.4,
            Rank = "SSS",
            Perfect = 9,
            Great = 1,
            TotalNotes = 10,
            Cleared = true,
        };

        var diffs = ReplaySimulator.CompareClaim(expected, actual);

        Assert.Multiple(() =>
        {
            Assert.That(diffs.Any(item => item.StartsWith("totalScore ")), Is.True);
            Assert.That(diffs.Any(item => item.StartsWith("accuracy ")), Is.True);
            Assert.That(diffs.Any(item => item.StartsWith("pp ")), Is.True);
            Assert.That(diffs.Any(item => item.StartsWith("rank ")), Is.True);
            Assert.That(diffs.Any(item => item.StartsWith("perfect ")), Is.True);
            Assert.That(diffs.Any(item => item.StartsWith("great ")), Is.True);
        });
    }

    [Test]
    public void VerifyRejectsMissingOrMismatchedRuntimeFingerprints()
    {
        var midi = ReplayTestData.BuildTwoSecondNoteMidi();
        var header = ReplayTestData.CreateHeader(autoMode: true);
        var events = new[]
        {
            ReplayEvent.Tick(0.0),
            ReplayEvent.Tick(500.0),
            ReplayEvent.Tick(1000.0),
            ReplayEvent.Tick(1500.0),
            ReplayEvent.Tick(2000.0),
        };
        var result = ReplaySimulator.Run(midi, header, events);
        header.Claim = result.Claim;
        header.ChartFingerprint = "wrong-runtime-chart";
        header.ConfigFingerprint = result.ConfigFingerprint;

        var mismatched = ReplaySimulator.Verify(header, result);
        header.ChartFingerprint = string.Empty;
        var missing = ReplaySimulator.Verify(header, result);

        Assert.Multiple(() =>
        {
            Assert.That(mismatched, Does.Contain(
                "chartFingerprint does not match the regenerated chart"));
            Assert.That(mismatched, Has.No.Member(
                "chartFingerprint is missing"));
            Assert.That(missing, Does.Contain("chartFingerprint is missing"));
        });
    }

    [Test]
    public void AbortedRecorderRejectsFurtherEventsAndFinish()
    {
        var recorder = new ReplayRecorder();
        recorder.Begin(ReplayTestData.CreateHeader(autoMode: true));
        recorder.Tick(10.0);

        recorder.Abort();

        Assert.Multiple(() =>
        {
            Assert.That(recorder.IsAborted, Is.True);
            Assert.That(recorder.IsActive, Is.False);
            Assert.That(() => recorder.Tick(20.0), Throws.InvalidOperationException);
            Assert.That(() => recorder.Finish(), Throws.InvalidOperationException);
        });
    }

    [Test]
    public void PhaseZeroGoldenFixtureReplaysToThePinnedV1Claim()
    {
        var fixturePath = Path.Combine(
            TestContext.CurrentContext.TestDirectory,
            "fixtures",
            "replay_phase0_golden.json");
        using var fixture = JsonDocument.Parse(File.ReadAllText(fixturePath));
        var root = fixture.RootElement;
        string JoinChunks(string propertyName)
        {
            return string.Concat(
                root.GetProperty(propertyName)
                    .EnumerateArray()
                    .Select(item => item.GetString()));
        }

        var midi = Convert.FromBase64String(JoinChunks("midiBase64Chunks"));
        var replay = Convert.FromBase64String(JoinChunks("replayBase64Chunks"));
        var decoded = ReplayCodec.Decode(replay);
        var result = ReplaySimulator.Run(midi, decoded.Header, decoded.Events);
        var expected = root.GetProperty("expected");

        Assert.Multiple(() =>
        {
            Assert.That(decoded.Header.SchemaVersion, Is.EqualTo(1));
            Assert.That(decoded.Header.ClientSelfCheck.Ok, Is.True);
            Assert.That(ReplaySimulator.Verify(decoded.Header, result), Is.Empty);
            Assert.That(result.ChartFingerprint,
                Is.EqualTo(expected.GetProperty("chartFingerprint").GetString()));
            Assert.That(result.ConfigFingerprint,
                Is.EqualTo(expected.GetProperty("configFingerprint").GetString()));
            Assert.That(result.Claim.TotalScore,
                Is.EqualTo(expected.GetProperty("totalScore").GetInt32()));
            Assert.That(result.Claim.MaxCombo,
                Is.EqualTo(expected.GetProperty("maxCombo").GetInt32()));
            Assert.That(result.Claim.Accuracy,
                Is.EqualTo(expected.GetProperty("accuracy").GetDouble()));
            Assert.That(result.Claim.Pp,
                Is.EqualTo(expected.GetProperty("pp").GetDouble()).Within(1e-12));
            Assert.That(result.Claim.Rank,
                Is.EqualTo(expected.GetProperty("rank").GetString()));
            Assert.That(result.Claim.Perfect,
                Is.EqualTo(expected.GetProperty("perfect").GetInt32()));
            Assert.That(result.Claim.Great,
                Is.EqualTo(expected.GetProperty("great").GetInt32()));
            Assert.That(result.Claim.Good,
                Is.EqualTo(expected.GetProperty("good").GetInt32()));
            Assert.That(result.Claim.Bad,
                Is.EqualTo(expected.GetProperty("bad").GetInt32()));
            Assert.That(result.Claim.Miss,
                Is.EqualTo(expected.GetProperty("miss").GetInt32()));
            Assert.That(result.Claim.TotalNotes,
                Is.EqualTo(expected.GetProperty("totalNotes").GetInt32()));
            Assert.That(result.Claim.Cleared,
                Is.EqualTo(expected.GetProperty("cleared").GetBoolean()));
            Assert.That(result.Judgments,
                Has.Count.EqualTo(expected.GetProperty("judgmentCount").GetInt32()));
            Assert.That(
                result.Judgments.Count(item => item.IsTailJudgment),
                Is.EqualTo(expected.GetProperty("tailJudgmentCount").GetInt32()));
        });
    }
}

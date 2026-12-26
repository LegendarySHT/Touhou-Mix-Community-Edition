using NUnit.Framework;
using System.Linq;
using Thmix.Core.Judge;
using Thmix.Core.Replay;
using Thmix.Core.Scoring;

namespace THMIX.CE.Tests;

[TestFixture]
public sealed class JudgeCoreTests
{
    [TestCase(0.0, JudgeResult.Perfect)]
    [TestCase(50.0, JudgeResult.Perfect)]
    [TestCase(50.001, JudgeResult.Great)]
    [TestCase(150.0, JudgeResult.Great)]
    [TestCase(200.0, JudgeResult.Good)]
    [TestCase(500.0, JudgeResult.Bad)]
    public void BlockJudgmentUsesInclusiveTimingBoundaries(
        double offsetMs,
        JudgeResult expected)
    {
        var core = CreateCore();
        Load(core, 0, 1000, 0, 0);
        core.Tick(1000 + offsetMs);

        var output = core.Key(1, 0, true)
            .Single(item => item.Kind == JudgeOutputKind.Judgment);

        Assert.Multiple(() =>
        {
            Assert.That(output.Result, Is.EqualTo(expected));
            Assert.That(output.TimingSeconds, Is.EqualTo(offsetMs / 1000.0).Within(1e-12));
            Assert.That(output.TriggerVibration, Is.True);
            Assert.That(output.IsTailJudgment, Is.False);
            Assert.That(output.LightLane, Is.True);
        });
    }

    [Test]
    public void UnhitBlockMissesAfterLeavingViewport()
    {
        var core = CreateCore(config => config.InvalidWindowMs = 50.0);
        Load(core, 0, 1000, 0, 0);

        var miss = core.Tick(5000.0)
            .Single(item => item.Kind == JudgeOutputKind.Judgment);

        Assert.Multiple(() =>
        {
            Assert.That(miss.Result, Is.EqualTo(JudgeResult.Miss));
            Assert.That(miss.TimingSeconds, Is.EqualTo(1.0));
            Assert.That(miss.SignedOffsetSeconds, Is.EqualTo(0.0));
            Assert.That(miss.LightLane, Is.False);
        });
    }

    [Test]
    public void AutoModeJudgesWithoutPlayerInput()
    {
        var core = CreateCore(config => config.AutoMode = true);
        Load(core, 0, 1000, 0, 0);

        var outputs = core.Tick(1000.0);

        Assert.That(
            outputs.Single(item => item.Kind == JudgeOutputKind.Judgment).Result,
            Is.EqualTo(JudgeResult.Perfect));
    }

    [Test]
    public void LongNaturalCompletionEmitsProgressAndPerfectTail()
    {
        var core = CreateCore();
        Load(core, 2, 1000, 0, 1000);
        core.Tick(1000.0);
        var head = core.Key(7, 0, true)
            .Single(item => item.Kind == JudgeOutputKind.Judgment);

        core.Tick(1500.0);
        var atEnd = core.Tick(2000.0);
        var tail = atEnd.Single(item => item.Kind == JudgeOutputKind.Judgment);
        var progress = atEnd.Where(item => item.Kind == JudgeOutputKind.LongHoldProgress).ToArray();

        Assert.Multiple(() =>
        {
            Assert.That(head.Result, Is.EqualTo(JudgeResult.Perfect));
            Assert.That(head.IsTailJudgment, Is.False);
            Assert.That(tail.Result, Is.EqualTo(JudgeResult.Perfect));
            Assert.That(tail.IsTailJudgment, Is.True);
            Assert.That(tail.PlayTailEffect, Is.True);
            Assert.That(tail.LightLane, Is.False);
            Assert.That(progress, Is.Not.Empty);
            Assert.That(progress[^1].Progress, Is.EqualTo(1.0));
        });
    }

    [Test]
    public void LongEarlyReleaseWithinGoodWindowGetsSignedTailJudgment()
    {
        var core = CreateCore();
        Load(core, 2, 1000, 0, 1000);
        core.Tick(1000.0);
        core.Key(7, 0, true);
        core.Tick(1900.0);

        var tail = core.Key(7, 0, false)
            .Single(item => item.Kind == JudgeOutputKind.Judgment);

        Assert.Multiple(() =>
        {
            Assert.That(tail.Result, Is.EqualTo(JudgeResult.Great));
            Assert.That(tail.SignedOffsetSeconds, Is.EqualTo(0.1).Within(1e-12));
            Assert.That(tail.IsTailJudgment, Is.True);
            Assert.That(tail.PlayTailEffect, Is.False);
        });
    }

    [Test]
    public void LongReleaseOutsideGoodWindowOrdersMissBeforeManualNoteOff()
    {
        var core = CreateCore();
        Load(core, 2, 1000, 0, 1000);
        core.Tick(1000.0);
        core.Key(7, 0, true);
        core.Tick(1200.0);

        var outputs = core.Key(7, 0, false);

        Assert.Multiple(() =>
        {
            Assert.That(
                outputs.Single(item => item.Kind == JudgeOutputKind.Judgment).Result,
                Is.EqualTo(JudgeResult.Miss));
            Assert.That(outputs[^1].Kind, Is.EqualTo(JudgeOutputKind.ManualNoteOff));
        });
    }

    [Test]
    public void TouchDragIntoPastSlideJudgesItAsSlide()
    {
        var core = CreateCore();
        Load(core, 1, 950, 0, 0);
        core.Tick(1000.0);

        core.Touch(1, 300.0f, 1000.0f, ReplayTouchPhase.Down);
        var output = core.Touch(1, 100.0f, 1000.0f, ReplayTouchPhase.Move)
            .Single(item => item.Kind == JudgeOutputKind.Judgment);

        Assert.Multiple(() =>
        {
            Assert.That(output.Result, Is.EqualTo(JudgeResult.Perfect));
            Assert.That(output.BlockType, Is.EqualTo((int)BlockType.Slide));
            Assert.That(output.NoteType, Is.EqualTo((int)BlockType.Slide));
        });
    }

    [Test]
    public void OnlyPerfectSlidesLetsTouchExitJudgeAnUpcomingSlide()
    {
        var core = CreateCore(config =>
        {
            config.OnlyPerfectSlides = true;
            config.CheckSlideWhenFingerUp = true;
        });
        Load(core, 1, 1100, 1, 0);
        core.Tick(1000.0);

        core.Touch(5, 300.0f, 1000.0f, ReplayTouchPhase.Down);
        core.Tick(1060.0);
        Assert.That(
            core.State.FindSlidesInStartRange(1, 300.0f, 50.0f, 1060.0f, 1110.0f, false, true),
            Is.EqualTo(new[] { 0 }));
        var output = core.Touch(5, 0.0f, 1000.0f, ReplayTouchPhase.Move)
            .Single(item => item.Kind == JudgeOutputKind.Judgment);

        Assert.Multiple(() =>
        {
            Assert.That(output.Result, Is.EqualTo(JudgeResult.Perfect));
            Assert.That(output.BlockType, Is.EqualTo((int)BlockType.Slide));
        });
    }

    [Test]
    public void FingerUpOptionJudgesUpcomingSlideOnExitingLane()
    {
        var core = CreateCore(config =>
        {
            config.OnlyPerfectSlides = true;
            config.CheckSlideWhenFingerUp = true;
        });
        Load(core, 1, 1080, 0, 0);
        core.Tick(1000.0);

        core.Touch(5, 100.0f, 1000.0f, ReplayTouchPhase.Down);
        core.Tick(1060.0);
        var output = core.Touch(5, 100.0f, 1000.0f, ReplayTouchPhase.Up)
            .Single(item => item.Kind == JudgeOutputKind.Judgment);

        Assert.That(output.Result, Is.EqualTo(JudgeResult.Perfect));
    }

    [Test]
    public void MouseAndTouchDuplicatePressIsIgnored()
    {
        var core = CreateCore();
        Load(core, 0, 1000, 0, 0);
        core.Tick(1000.0);

        var first = core.Touch(-1, 100.0f, 1000.0f, ReplayTouchPhase.Down)
            .Count(item => item.Kind == JudgeOutputKind.Judgment);
        var duplicate = core.Touch(9, 100.0f, 1000.0f, ReplayTouchPhase.Down)
            .Count(item => item.Kind == JudgeOutputKind.Judgment);

        Assert.Multiple(() =>
        {
            Assert.That(first, Is.EqualTo(1));
            Assert.That(duplicate, Is.EqualTo(0));
        });
    }

    [TestCase(0, 1)]
    [TestCase(1, 0)]
    public void JudgeModeSelectsNearestOrEarliestBlock(int mode, int expectedNote)
    {
        var core = CreateCore(config =>
        {
            config.JudgeMode = mode;
            config.ViewportHeight = 2000.0f;
            config.NoteJudgeWidth = 100.0f;
            config.FallDistance = 100.0f;
        });
        LoadMany(
            core,
            new[] { 920.0f, 1080.0f },
            new[] { 0.0f, 0.0f },
            new[] { 0, 0 },
            new[] { 0, 0 });
        core.Tick(1090.0);

        var output = core.Key(1, 0, true)
            .Single(item => item.Kind == JudgeOutputKind.Judgment);

        Assert.That(output.NoteIndex, Is.EqualTo(expectedNote));
    }

    [Test]
    public void LimitFailureStopsFurtherJudging()
    {
        var core = CreateCore(config => config.LimitMode = 1);
        Load(core, 0, 1000, 0, 0);

        var missOutputs = core.Tick(5000.0);
        var afterFailure = core.Key(1, 0, true);

        Assert.Multiple(() =>
        {
            Assert.That(core.IsLimitFailActive, Is.True);
            Assert.That(
                missOutputs.Any(item => item.Kind == JudgeOutputKind.LimitFailed),
                Is.True);
            Assert.That(afterFailure, Is.Empty);
        });
    }

    [Test]
    public void ApplyStateHotUpdatesFinishingModeWithoutResettingNotes()
    {
        var core = CreateCore(config => config.LimitMode = 2);
        Load(core, 0, 1000, 0, 0);
        core.Tick(1100.0);
        var state = core.Config;
        state.IsFinishingGame = true;
        core.ApplyState(state);

        var output = core.Key(1, 0, true)
            .Single(item => item.Kind == JudgeOutputKind.Judgment);

        Assert.Multiple(() =>
        {
            Assert.That(output.Result, Is.EqualTo(JudgeResult.Great));
            Assert.That(core.IsLimitFailActive, Is.False);
        });
    }

    [Test]
    public void ConfigureAndApplyStatePreserveSpawnColors()
    {
        var core = CreateCore();
        core.State.ConfigureSpawn(
            2,
            new[] { 100.0f, 300.0f },
            100.0f,
            new[] { 0.25f, 0.5f, 0.75f, 1.0f, 1f, 0f, 0f, 1f, 0f, 1f, 0f, 1f },
            Array.Empty<float>(),
            Array.Empty<byte>(),
            20.0f,
            20.0f,
            20.0f,
            20.0f);
        var config = core.Config;
        core.Configure(config);
        core.ApplyState(config);
        Load(core, 0, 1000, 0, 0);
        core.Tick(0.0);

        Assert.Multiple(() =>
        {
            Assert.That(core.State.GetColorR(0), Is.EqualTo(0.25f));
            Assert.That(core.State.GetColorG(0), Is.EqualTo(0.5f));
            Assert.That(core.State.GetColorB(0), Is.EqualTo(0.75f));
            Assert.That(core.State.GetColorA(0), Is.EqualTo(1.0f));
        });
    }

    private static JudgeCore CreateCore(Action<ReplayJudgeConfig>? configure = null)
    {
        var config = new ReplayJudgeConfig
        {
            Windows = new ReplayJudgeWindows(50.0, 150.0, 200.0, 500.0),
            JudgeMode = 1,
            JudgeWindowMs = 0,
            InvalidWindowMs = -1.0,
            LaneCount = 2,
            ViewportWidth = 400.0f,
            ViewportHeight = 2000.0f,
            JudgeLineY = 1000.0f,
            BlockHalfHeight = 20.0f,
            SlideHalfHeight = 20.0f,
            LongHeadHalfHeight = 20.0f,
            LongTailHalfHeight = 20.0f,
            LeadTimeMs = 10_000.0f,
            FallPreMs = 1000.0f,
            FallSpeed = 1.0f,
            AfterSpeedInv = 1.0f,
            FallDistance = 2000.0f,
            LaneCenters = new[] { 100.0f, 300.0f },
            BeforeCurveLut = new[] { 0.0f, 1.0f },
            AfterCurveLut = new[] { 0.0f, 1.0f },
        };
        configure?.Invoke(config);
        var core = new JudgeCore();
        core.Configure(config);
        return core;
    }

    private static void Load(JudgeCore core, int type, float start, int lane, float duration)
        => LoadMany(core, new[] { start }, new[] { duration }, new[] { lane }, new[] { type });

    private static void LoadMany(
        JudgeCore core,
        float[] starts,
        float[] durations,
        int[] lanes,
        int[] types)
    {
        core.LoadSequences(
            starts,
            durations,
            lanes,
            lanes.Select((_, index) => 60 + index).ToArray(),
            types);
    }
}

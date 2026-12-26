using NUnit.Framework;
using Thmix.Core;

namespace THMIX.CE.Tests;

[TestFixture]
public sealed class ThmixCoreVersionsTests
{
    [Test]
    public void ReplaySchemaStartsAtVersionOne()
    {
        Assert.That(ThmixCoreVersions.ReplaySchema, Is.EqualTo(1));
    }
}

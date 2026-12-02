<?php

namespace Tests\Unit;

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\Attributes\Group;
use PHPUnit\Framework\Attributes\Test;
use PHPUnit\Framework\TestCase;

/**
 * Not a test: mentions function testNothing() in a comment.
 */
abstract class BaseMathTest extends TestCase
{
    public function testInheritedFromAbstract(): void {}
}

final class MathTest extends TestCase
{
    private string $sql = <<<SQL
        SELECT * FROM users WHERE name = 'it(' -- test('fake')
    SQL;

    public function test_addition(): void
    {
        $this->assertSame(4, 2 + 2);
        $name = Foo::class;
        $s = "function testInString() { }";
    }

    #[Test]
    #[Group('slow'), Group('math')]
    public function it_divides(): void {}

    /**
     * @test
     * @group legacy
     */
    public function multiplies(): void {}

    #[DataProvider('numbers')]
    public function testWithProvider(int $a): void {}

    public static function numbers(): array { return [[1], [2]]; }

    protected function testProtectedIsIgnored(): void {}

    private function helper(): void
    {
        $anon = new class {
            public function testInAnonymousClass(): void {}
        };
    }
}

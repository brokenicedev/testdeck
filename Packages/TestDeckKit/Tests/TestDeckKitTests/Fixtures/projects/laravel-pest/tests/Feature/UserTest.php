<?php

use App\Models\User;

uses(Tests\TestCase::class);

beforeEach(function () {
    $this->user = User::factory()->create();
});

test('users can be listed', function () {
    $this->get('/users')->assertOk();
});

it('creates a user', function (string $email) {
    expect($email)->toContain('@');
})->with(['a@b.c', 'd@e.f'])->group('users', 'db');

describe('profile', function () {
    it('shows the profile', function () {
        $this->it('not a test');
    });

    describe('when guest', function () {
        test("redirects to \"login\"", fn () => $this->get('/profile')->assertRedirect());
    });
});

describe('arrow', fn () => it('inside arrow describe'));

it('is pending')->todo();

test('skipped one', function () {})->skip('flaky');

arch('models')->expect('App\Models')->toExtend('Illuminate\Database\Eloquent\Model');

function test_helper_function() {}

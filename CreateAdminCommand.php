<?php

namespace App\Console\Commands;

use App\Constants\Roles;
use App\Models\User;
use App\Settings\UserSettings;
use Illuminate\Console\Command;
use Illuminate\Support\Facades\Hash;
use Illuminate\Support\Facades\Validator;
use Illuminate\Support\Str;

class CreateAdminCommand extends Command
{
    /**
     * Mật khẩu có thể truyền bằng --password, nhưng nên để trống để nhập an toàn.
     *
     * @var string
     */
    protected $signature = 'panel:create-admin {--name=} {--email=} {--password=}';

    /**
     * @var string
     */
    protected $description = 'Tạo tài khoản admin trực tiếp trong database (không cần Pterodactyl)';

    public function handle(UserSettings $user_settings): int
    {
        $name = $this->option('name') ?? $this->ask('Tên hiển thị của admin');
        $email = $this->option('email') ?? $this->ask('Email đăng nhập');
        $password = $this->option('password') ?? $this->secret('Mật khẩu (tối thiểu 8 ký tự)');

        $validator = Validator::make([
            'name' => $name,
            'email' => $email,
            'password' => $password,
        ], [
            'name' => 'required|string|max:255',
            'email' => 'required|email|max:255|unique:users,email',
            'password' => 'required|string|min:8|max:60',
        ]);

        if ($validator->fails()) {
            $this->error($validator->errors()->first());

            return self::FAILURE;
        }

        $user = User::create([
            'name' => $name,
            'email' => $email,
            'password' => Hash::make($password),
            'credits' => $user_settings->initial_credits,
            'server_limit' => $user_settings->initial_server_limit,
            'referral_code' => Str::upper(Str::random(8)),
        ]);

        $user->email_verified_at = now();
        $user->save();
        $user->syncRoles(Roles::ADMIN_ROLE_ID);

        $this->info("Đã tạo admin: {$user->email} (ID {$user->id})");

        return self::SUCCESS;
    }
}

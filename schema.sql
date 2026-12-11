-- ALPHA SHOP: dán toàn bộ file này vào Supabase > SQL Editor > Run (chạy 1 lần)

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text,
  balance integer not null default 0 check (balance >= 0),
  is_admin boolean not null default false,
  created_at timestamptz not null default now()
);

create table public.products (
  id bigint generated always as identity primary key,
  game text not null,
  name text not null,
  description text default '',
  image_url text default '',
  price integer not null check (price >= 0),
  sold boolean not null default false,
  created_at timestamptz not null default now()
);

create table public.product_secrets (
  product_id bigint primary key references public.products(id) on delete cascade,
  login_info text not null
);

create table public.orders (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id),
  product_id bigint not null references public.products(id),
  price integer not null,
  created_at timestamptz not null default now()
);

create table public.topups (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  amount integer not null,
  created_at timestamptz not null default now()
);

-- Hàm kiểm tra admin
create or replace function public.is_admin() returns boolean
language sql security definer stable set search_path = public as $$
  select coalesce((select is_admin from public.profiles where id = auth.uid()), false)
$$;

-- Tự tạo hồ sơ (số dư 0đ) khi có người đăng ký
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, email) values (new.id, new.email);
  return new;
end $$;

create trigger on_auth_user_created
after insert on auth.users
for each row execute function public.handle_new_user();

-- Bảo mật theo dòng (RLS)
alter table public.profiles enable row level security;
alter table public.products enable row level security;
alter table public.product_secrets enable row level security;
alter table public.orders enable row level security;
alter table public.topups enable row level security;

-- Hồ sơ: chỉ xem của mình (admin xem tất cả). Không ai tự sửa số dư được.
create policy "profiles_read" on public.profiles for select
  using (id = auth.uid() or public.is_admin());

-- Sản phẩm: ai cũng xem được, chỉ admin thêm/sửa/xóa
create policy "products_read" on public.products for select using (true);
create policy "products_admin_insert" on public.products for insert with check (public.is_admin());
create policy "products_admin_update" on public.products for update using (public.is_admin());
create policy "products_admin_delete" on public.products for delete using (public.is_admin());

-- Thông tin đăng nhập acc: chỉ admin hoặc người đã mua mới thấy
create policy "secrets_read" on public.product_secrets for select
  using (
    public.is_admin()
    or exists (select 1 from public.orders o
               where o.product_id = product_secrets.product_id and o.user_id = auth.uid())
  );
create policy "secrets_admin_insert" on public.product_secrets for insert with check (public.is_admin());
create policy "secrets_admin_update" on public.product_secrets for update using (public.is_admin());
create policy "secrets_admin_delete" on public.product_secrets for delete using (public.is_admin());

-- Đơn hàng: xem của mình (admin xem tất cả)
create policy "orders_read" on public.orders for select
  using (user_id = auth.uid() or public.is_admin());

create policy "topups_read" on public.topups for select
  using (user_id = auth.uid() or public.is_admin());

-- Mua hàng: kiểm tra số dư ngay trong database, không thể lách từ trình duyệt
create or replace function public.buy_product(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare v_price integer; v_bal integer; v_sold boolean;
begin
  if auth.uid() is null then raise exception 'Bạn cần đăng nhập'; end if;
  select price, sold into v_price, v_sold from public.products where id = p_id for update;
  if not found then raise exception 'Sản phẩm không tồn tại'; end if;
  if v_sold then raise exception 'Acc này đã có người mua'; end if;
  select balance into v_bal from public.profiles where id = auth.uid() for update;
  if v_bal < v_price then raise exception 'Không đủ số dư'; end if;
  update public.profiles set balance = balance - v_price where id = auth.uid();
  update public.products set sold = true where id = p_id;
  insert into public.orders (user_id, product_id, price) values (auth.uid(), p_id, v_price);
end $$;

-- Cộng/trừ tiền cho tài khoản: chỉ admin
create or replace function public.admin_add_balance(p_user uuid, p_amount integer) returns integer
language plpgsql security definer set search_path = public as $$
declare v_new integer;
begin
  if not public.is_admin() then raise exception 'Chỉ admin mới làm được'; end if;
  update public.profiles set balance = balance + p_amount where id = p_user returning balance into v_new;
  if not found then raise exception 'Không tìm thấy tài khoản'; end if;
  if p_amount > 0 then insert into public.topups (user_id, amount) values (p_user, p_amount); end if;
  return v_new;
end $$;

-- Top 10 tổng tiền đã được cộng (tên ẩn bớt: ph***)
create or replace function public.get_leaderboard() returns table(display text, total bigint)
language sql security definer stable set search_path = public as $$
  select left(split_part(p.email, '@', 1), 2) || '***' as display, sum(t.amount)::bigint as total
  from public.topups t join public.profiles p on p.id = t.user_id
  group by p.id, p.email
  having sum(t.amount) > 0
  order by total desc
  limit 10
$$;

revoke all on function public.buy_product(bigint) from public, anon;
revoke all on function public.admin_add_balance(uuid, integer) from public, anon;
grant execute on function public.buy_product(bigint) to authenticated;
grant execute on function public.admin_add_balance(uuid, integer) to authenticated;
grant execute on function public.get_leaderboard() to anon, authenticated;

-- ===== TÚI MÙ 9K / 19K / 59K =====
create table if not exists public.blind_items (
  id bigint generated always as identity primary key,
  tier integer not null check (tier in (9000, 19000, 59000)),
  game text not null default '',
  name text not null,
  description text default '',
  login_info text not null,
  sold boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists public.blind_orders (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id),
  tier integer not null,
  game text,
  name text,
  description text,
  login_info text not null,
  created_at timestamptz not null default now()
);

alter table public.blind_items enable row level security;
alter table public.blind_orders enable row level security;

-- Kho túi mù: chỉ admin thấy (khách không xem được bên trong có gì)
create policy "blind_items_admin" on public.blind_items for all
  using (public.is_admin()) with check (public.is_admin());
create policy "blind_orders_read" on public.blind_orders for select
  using (user_id = auth.uid() or public.is_admin());

-- Mở túi: kiểm tra số dư, bốc ngẫu nhiên 1 acc còn hàng, trừ tiền
create or replace function public.buy_blind_bag(p_tier integer) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_bal integer; v_item public.blind_items%rowtype;
begin
  if auth.uid() is null then raise exception 'Bạn cần đăng nhập'; end if;
  if p_tier not in (9000, 19000, 59000) then raise exception 'Túi không hợp lệ'; end if;
  select balance into v_bal from public.profiles where id = auth.uid() for update;
  if v_bal < p_tier then raise exception 'Không đủ số dư'; end if;
  select * into v_item from public.blind_items
    where tier = p_tier and not sold order by random() limit 1 for update skip locked;
  if not found then raise exception 'Túi này đã hết, quay lại sau nhé'; end if;
  update public.profiles set balance = balance - p_tier where id = auth.uid();
  update public.blind_items set sold = true where id = v_item.id;
  insert into public.blind_orders (user_id, tier, game, name, description, login_info)
    values (auth.uid(), p_tier, v_item.game, v_item.name, v_item.description, v_item.login_info);
  return jsonb_build_object('game', v_item.game, 'name', v_item.name,
    'description', v_item.description, 'login_info', v_item.login_info);
end $$;

-- Số túi còn lại của mỗi loại (ai cũng xem được, không lộ nội dung)
create or replace function public.get_blind_stock() returns table(tier integer, remaining bigint)
language sql security definer stable set search_path = public as $$
  select t.tier, count(b.id) as remaining
  from (values (9000), (19000), (59000)) as t(tier)
  left join public.blind_items b on b.tier = t.tier and not b.sold
  group by t.tier order by t.tier
$$;

revoke all on function public.buy_blind_bag(integer) from public, anon;
grant execute on function public.buy_blind_bag(integer) to authenticated;
grant execute on function public.get_blind_stock() to anon, authenticated;

-- SAU KHI bạn tự đăng ký tài khoản của mình trên web, chạy dòng dưới (đổi email) để thành admin:
-- update public.profiles set is_admin = true where email = 'EMAIL_CUA_BAN@gmail.com';

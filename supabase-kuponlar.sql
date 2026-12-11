-- =====================================================================
-- Brothers Teknoloji - İndirim kodları (kuponlar)
-- Supabase panel > SQL Editor > New query > tamamını yapıştırın > RUN
-- Tekrar çalıştırmak güvenlidir.
-- =====================================================================

create table if not exists public.coupons (
  code         text primary key,                 -- büyük harfle saklanır, örn. HOSGELDIN10
  title        text default '',
  type         text not null check (type in ('percentage','fixed','freeShipping','xForY')),
  value        numeric(12,2) not null default 0, -- yüzde / TL / X (X al 1 öde)
  min_basket   numeric(12,2) not null default 0, -- minimum sepet tutarı
  usage_limit  int not null default 1000000,
  used         int not null default 0,
  start_date   date not null default current_date,
  end_date     date not null default (current_date + 365),
  active       boolean not null default true,
  channels     text[] default array['web','mobile'],
  note         text default '',
  created_at   timestamptz default now()
);

create table if not exists public.coupon_redemptions (
  order_no    text primary key,
  code        text not null references public.coupons(code) on delete cascade,
  created_at  timestamptz default now()
);

-- Kodlar dışarıdan LİSTELENEMESİN: tablolara doğrudan okuma/yazma izni yok,
-- yalnızca aşağıdaki iki fonksiyon kullanılabilir.
alter table public.coupons enable row level security;
alter table public.coupon_redemptions enable row level security;

-- Türkçe para biçimi: 2500 -> 2.500,00
create or replace function public.bt_tl(v numeric) returns text language sql immutable as $f$
  select translate(to_char(v, 'FM999,999,999,990.00'), ',.', '.,')
$f$;

-- Kupon kontrolü (sitedeki evaluateCoupon ile aynı kurallar)
create or replace function public.check_coupon(p_code text, p_subtotal numeric, p_quantity int default 1)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare
  c public.coupons%rowtype;
  v_code text := upper(trim(coalesce(p_code, '')));
  v_discount numeric := 0;
  v_free boolean := false;
  v_label text;
  v_group int;
begin
  if v_code = '' then return jsonb_build_object('ok', false, 'message', 'Kupon kodu girin.'); end if;
  if coalesce(p_subtotal, 0) <= 0 then return jsonb_build_object('ok', false, 'message', 'Sepetinizde ürün bulunmuyor.'); end if;

  select * into c from public.coupons where upper(code) = v_code;
  if not found then return jsonb_build_object('ok', false, 'message', 'Kupon kodu geçersiz.'); end if;
  if not c.active then return jsonb_build_object('ok', false, 'message', 'Bu kupon şu an kullanılamıyor.'); end if;
  if c.end_date < current_date then return jsonb_build_object('ok', false, 'message', 'Bu kuponun süresi dolmuş.'); end if;
  if c.start_date > current_date then return jsonb_build_object('ok', false, 'message', 'Bu kupon henüz başlamadı.'); end if;
  if c.used >= c.usage_limit then return jsonb_build_object('ok', false, 'message', 'Kupon kontenjanı doldu.'); end if;
  if p_subtotal < c.min_basket then
    return jsonb_build_object('ok', false, 'message',
      'Bu kupon için minimum sepet tutarı ' || public.bt_tl(c.min_basket) || ' ₺.');
  end if;

  if c.type = 'percentage' then
    v_discount := p_subtotal * c.value / 100;
    v_label := '%' || trim(trailing '.' from trim(trailing '0' from c.value::text)) || ' indirim';
  elsif c.type = 'fixed' then
    v_discount := least(c.value, p_subtotal);
    v_label := public.bt_tl(c.value) || ' ₺ indirim';
  elsif c.type = 'freeShipping' then
    v_free := true;
    v_label := 'ücretsiz kargo';
  elsif c.type = 'xForY' then
    v_group := greatest(2, round(c.value)::int);
    if coalesce(p_quantity, 0) < v_group then
      return jsonb_build_object('ok', false, 'message', 'Bu kupon için en az ' || v_group || ' adet ürün gerekli.');
    end if;
    v_discount := (p_subtotal / p_quantity) * floor(p_quantity / v_group);
    v_label := v_group || ' Al 1 Öde';
  end if;

  v_discount := least(round(v_discount, 2), round(p_subtotal, 2));
  return jsonb_build_object('ok', true, 'code', c.code, 'discount', v_discount, 'freeShipping', v_free,
    'label', v_label, 'message', c.code || ' uygulandı · ' || v_label);
end $f$;

-- Başarılı siparişte kuponu "kullanıldı" say (aynı sipariş iki kez sayılmaz)
create or replace function public.redeem_coupon(p_code text, p_order_no text)
returns boolean language plpgsql security definer set search_path = public as $f$
declare v_code text;
begin
  select code into v_code from public.coupons where upper(code) = upper(trim(p_code));
  if v_code is null or coalesce(p_order_no, '') = '' then return false; end if;
  insert into public.coupon_redemptions(order_no, code) values (p_order_no, v_code) on conflict do nothing;
  if not found then return false; end if;
  update public.coupons set used = used + 1 where code = v_code;
  return true;
end $f$;

revoke all on function public.check_coupon(text, numeric, int) from public;
revoke all on function public.redeem_coupon(text, text) from public;
grant execute on function public.check_coupon(text, numeric, int) to anon, authenticated;
grant execute on function public.redeem_coupon(text, text) to anon, authenticated;

-- ÖRNEK KUPONLAR (istemezseniz silin ya da active = false yapın)
insert into public.coupons (code, title, type, value, min_basket, end_date) values
  ('HOSGELDIN10', 'Hoş geldin %10', 'percentage', 10, 0,    current_date + 90),
  ('KARGOBEDAVA', 'Ücretsiz kargo', 'freeShipping', 0, 0,   current_date + 90),
  ('250TL',       '250 TL indirim', 'fixed',      250, 2500, current_date + 90)
on conflict (code) do nothing;

-- Yeni kupon eklemek için örnek:
-- insert into public.coupons (code, title, type, value, min_basket, usage_limit, end_date)
-- values ('YILBASI20', 'Yılbaşı %20', 'percentage', 20, 1000, 500, '2027-01-05');

select code, type, value, min_basket, end_date, active from public.coupons order by created_at;

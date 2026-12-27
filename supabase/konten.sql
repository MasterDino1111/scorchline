create table public.sc_konten(
 id uuid primary key default gen_random_uuid(), name text not null, schluessel text not null unique, hash text not null,
 fehler int not null default 0, gesperrt timestamptz, spiele int not null default 0, siege int not null default 0,
 mp_spiele int not null default 0, mp_siege int not null default 0, kills bigint not null default 0, lithium bigint not null default 0,
 zeit bigint not null default 0, letztes timestamptz, erstellt timestamptz not null default now());
create table public.sc_sitzungen(token text primary key, konto uuid not null references public.sc_konten on delete cascade, bis timestamptz not null default now()+interval '90 days');
create index sc_sitzungen_konto on public.sc_sitzungen(konto);
create table public.sc_staende(konto uuid not null references public.sc_konten on delete cascade, art text not null check(art in('normal','welt')), daten jsonb, stand bigint not null, primary key(konto,art));
alter table public.sc_konten enable row level security; alter table public.sc_sitzungen enable row level security; alter table public.sc_staende enable row level security;
revoke all on public.sc_konten, public.sc_sitzungen, public.sc_staende from anon, authenticated;

create function public.sc_wer(p_token text) returns uuid language sql stable security definer set search_path='' as $$
 select konto from public.sc_sitzungen where token=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex') and bis>now() $$;
create function public.sc_profil(p_id uuid) returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('name',k.name,'spiele',k.spiele,'siege',k.siege,'mp_spiele',k.mp_spiele,'mp_siege',k.mp_siege,'kills',k.kills,'lithium',k.lithium,'zeit',k.zeit,
 'staende',coalesce((select jsonb_object_agg(s.art,s.stand) from public.sc_staende s where s.konto=k.id and s.daten is not null),'{}'::jsonb)) from public.sc_konten k where k.id=p_id $$;
create function public.sc_sitzung(p_id uuid) returns text language plpgsql security definer set search_path='' as $$
declare t text:=encode(extensions.gen_random_bytes(32),'hex'); begin
 delete from public.sc_sitzungen where bis<now() or token in(select token from public.sc_sitzungen where konto=p_id order by bis desc offset 9);
 insert into public.sc_sitzungen(token,konto) values(encode(extensions.digest(t,'sha256'),'hex'),p_id); return t; end $$;

create function public.sc_registrieren(p_name text,p_pass text) returns jsonb language plpgsql security definer set search_path='' as $$
declare n text:=btrim(coalesce(p_name,'')); i uuid; begin
 if n !~ '^[[:alnum:]_ .-]{3,16}$' then return jsonb_build_object('fehler','name'); end if;
 if length(coalesce(p_pass,''))<8 or octet_length(p_pass)>72 then return jsonb_build_object('fehler','pass'); end if;
 if (select count(*) from public.sc_konten where erstellt>now()-interval '1 hour')>=200 then return jsonb_build_object('fehler','voll'); end if;
 insert into public.sc_konten(name,schluessel,hash) values(n,lower(n),extensions.crypt(p_pass,extensions.gen_salt('bf',10))) on conflict(schluessel) do nothing returning id into i;
 if i is null then return jsonb_build_object('fehler','vergeben'); end if;
 return jsonb_build_object('token',public.sc_sitzung(i),'profil',public.sc_profil(i)); end $$;
create function public.sc_anmelden(p_name text,p_pass text) returns jsonb language plpgsql security definer set search_path='' as $$
declare k public.sc_konten; begin
 select * into k from public.sc_konten where schluessel=lower(btrim(coalesce(p_name,''))) for update;
 if not found then perform extensions.crypt(left(coalesce(p_pass,''),72),extensions.gen_salt('bf',10)); return jsonb_build_object('fehler','falsch'); end if;
 if k.gesperrt>now() then return jsonb_build_object('fehler','gesperrt'); end if;
 if octet_length(coalesce(p_pass,''))>72 or k.hash<>extensions.crypt(coalesce(p_pass,''),k.hash) then
  update public.sc_konten set fehler=case when k.fehler>=4 then 0 else k.fehler+1 end, gesperrt=case when k.fehler>=4 then now()+interval '5 minutes' end where id=k.id;
  return jsonb_build_object('fehler','falsch'); end if;
 update public.sc_konten set fehler=0,gesperrt=null where id=k.id;
 return jsonb_build_object('token',public.sc_sitzung(k.id),'profil',public.sc_profil(k.id)); end $$;
create function public.sc_ich(p_token text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 update public.sc_sitzungen set bis=now()+interval '90 days' where token=encode(extensions.digest(p_token,'sha256'),'hex');
 return jsonb_build_object('profil',public.sc_profil(i)); end $$;
create function public.sc_abmelden(p_token text) returns void language sql security definer set search_path='' as $$
 delete from public.sc_sitzungen where token=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex') $$;
create function public.sc_ergebnis(p_token text,p_mp boolean,p_sieg boolean,p_kills int,p_lithium int,p_zeit int) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 update public.sc_konten set spiele=spiele+1,siege=siege+(case when p_sieg then 1 else 0 end),mp_spiele=mp_spiele+(case when p_mp then 1 else 0 end),mp_siege=mp_siege+(case when p_mp and p_sieg then 1 else 0 end),
  kills=kills+least(greatest(coalesce(p_kills,0),0),5000),lithium=lithium+least(greatest(coalesce(p_lithium,0),0),5000000),zeit=zeit+least(greatest(coalesce(p_zeit,0),0),86400),letztes=now()
  where id=i and (letztes is null or letztes<now()-interval '45 seconds');
 return jsonb_build_object('profil',public.sc_profil(i)); end $$;
create function public.sc_sichern(p_token text,p_art text,p_daten jsonb,p_stand bigint) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 if p_art is null or p_art not in('normal','welt') or p_stand is null or octet_length(p_daten::text)>3000000 then return jsonb_build_object('fehler','daten'); end if;
 insert into public.sc_staende(konto,art,daten,stand) values(i,p_art,p_daten,p_stand) on conflict(konto,art) do update set daten=excluded.daten,stand=excluded.stand;
 return jsonb_build_object('ok',true); end $$;
create function public.sc_laden(p_token text,p_art text) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 return coalesce((select jsonb_build_object('daten',daten,'stand',stand) from public.sc_staende where konto=i and art=p_art),'{}'::jsonb); end $$;
create function public.sc_rangliste() returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('name',name,'mp_siege',mp_siege,'siege',siege,'kills',kills)),'[]'::jsonb) from (select * from public.sc_konten where spiele>0 order by mp_siege desc,siege desc,kills desc limit 20) t $$;
create function public.sc_loeschen(p_token text,p_pass text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); r jsonb; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 r:=public.sc_anmelden((select name from public.sc_konten where id=i),p_pass); if r ? 'fehler' then return r; end if;
 delete from public.sc_konten where id=i; return jsonb_build_object('ok',true); end $$;
revoke execute on function public.sc_wer(text),public.sc_profil(uuid),public.sc_sitzung(uuid),public.sc_registrieren(text,text),public.sc_anmelden(text,text),public.sc_ich(text),public.sc_abmelden(text),public.sc_ergebnis(text,boolean,boolean,int,int,int),public.sc_sichern(text,text,jsonb,bigint),public.sc_laden(text,text),public.sc_rangliste(),public.sc_loeschen(text,text) from public,anon,authenticated;
grant execute on function public.sc_registrieren(text,text),public.sc_anmelden(text,text),public.sc_ich(text),public.sc_abmelden(text),public.sc_ergebnis(text,boolean,boolean,int,int,int),public.sc_sichern(text,text,jsonb,bigint),public.sc_laden(text,text),public.sc_rangliste(),public.sc_loeschen(text,text) to anon;

-- Abzeichen und Bestenliste
alter table public.sc_konten add column if not exists werte jsonb not null default '{}'::jsonb;
create or replace function public.sc_bestenliste(p_art text) returns jsonb language sql stable security definer set search_path to '' as $$
 select coalesce(jsonb_agg(jsonb_build_object('name',name,'wert',wert) order by wert desc,name),'[]'::jsonb) from (
  select name,case p_art when 'siege' then siege when 'mp_siege' then mp_siege when 'kills' then kills when 'welle' then coalesce((werte->>'welle')::bigint,0) when 'abz' then coalesce((werte->>'abz')::bigint,0) else 0 end as wert
  from public.sc_konten order by 2 desc,1 limit 20) t where wert>0 $$;
create or replace function public.sc_werte(p_token text,p_plus jsonb) returns jsonb language plpgsql security definer set search_path to '' as $$
declare i uuid:=public.sc_wer(p_token); w jsonb; k text; n numeric; a numeric; begin
 if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 select werte into w from public.sc_konten where id=i for update;
 if jsonb_typeof(p_plus)='object' then
  foreach k in array array['roll','panzer','gebaeude','schiffe','flieger','sw','fang','elite','lager','huegel','siege','koop','mauer','karten','welle','abz','ausb','kamp'] loop
   if jsonb_typeof(p_plus->k)='number' then
    n:=least(greatest(floor((p_plus->>k)::numeric),0),5000); a:=coalesce((w->>k)::numeric,0);
    w:=jsonb_set(w,array[k],to_jsonb(case when k='ausb' then greatest(a,least(n,1)) when k='kamp' then greatest(a,least(n,27)) when k in('welle','abz') then greatest(a,least(n,999)) else least(a+n,10000000) end));
   end if; end loop;
  update public.sc_konten set werte=w where id=i; end if;
 return jsonb_build_object('werte',w); end $$;
grant execute on function public.sc_bestenliste(text),public.sc_werte(text,jsonb) to anon;

-- Siege nach Gegnerstärke: werte.sg0 bis sg3 (Rekrut, Veteran, General, Marschall)
create function public.sc_ergebnis2(p_token text,p_mp boolean,p_sieg boolean,p_kills int,p_lithium int,p_zeit int,p_grad int) returns jsonb language plpgsql security definer set search_path to '' as $$
declare i uuid:=public.sc_wer(p_token); k text:='sg'||p_grad; begin
 if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 if p_sieg and not coalesce(p_mp,false) and p_grad between 0 and 3 then
  update public.sc_konten set werte=jsonb_set(werte,array[k],to_jsonb(coalesce((werte->>k)::numeric,0)+1)) where id=i and (letztes is null or letztes<now()-interval '45 seconds');
 end if;
 return public.sc_ergebnis(p_token,p_mp,p_sieg,p_kills,p_lithium,p_zeit); end $$;
create or replace function public.sc_bestenliste(p_art text) returns jsonb language sql stable security definer set search_path to '' as $$
 select coalesce(jsonb_agg(jsonb_build_object('name',name,'wert',wert) order by wert desc,name),'[]'::jsonb) from (
  select name,case when p_art='siege' then siege when p_art='mp_siege' then mp_siege when p_art='kills' then kills when p_art in('welle','abz','sg0','sg1','sg2','sg3') then coalesce((werte->>p_art)::bigint,0) else 0 end as wert
  from public.sc_konten order by 2 desc,1 limit 20) t where wert>0 $$;
create or replace function public.sc_profil(p_id uuid) returns jsonb language sql stable security definer set search_path to '' as $$
 select jsonb_build_object('name',k.name,'spiele',k.spiele,'siege',k.siege,'mp_spiele',k.mp_spiele,'mp_siege',k.mp_siege,'kills',k.kills,'lithium',k.lithium,'zeit',k.zeit,
 'sg',jsonb_build_array(coalesce(k.werte->'sg0','0'),coalesce(k.werte->'sg1','0'),coalesce(k.werte->'sg2','0'),coalesce(k.werte->'sg3','0')),
 'staende',coalesce((select jsonb_object_agg(s.art,s.stand) from public.sc_staende s where s.konto=k.id and s.daten is not null),'{}'::jsonb)) from public.sc_konten k where k.id=p_id $$;
revoke execute on function public.sc_ergebnis2(text,boolean,boolean,int,int,int,int) from public,authenticated;
grant execute on function public.sc_ergebnis2(text,boolean,boolean,int,int,int,int) to anon;

-- Freunde, Shop, Credits, Sichtbarkeit in der Rangliste
alter table public.sc_konten add column if not exists zeigen boolean not null default true, add column if not exists credits int not null default 500, add column if not exists heute int not null default 0, add column if not exists tag date, add column if not exists geschenk date,
 add column if not exists deko jsonb not null default '{}'::jsonb, add column if not exists skins jsonb not null default '{}'::jsonb, add column if not exists da timestamptz, add column if not exists lage text not null default 'off', add column if not exists wo text not null default '';
create table public.sc_shop(id text primary key, preis int not null check(preis>0));
create table public.sc_besitz(konto uuid not null references public.sc_konten on delete cascade, id text not null references public.sc_shop on delete cascade, zeit timestamptz not null default now(), primary key(konto,id));
create table public.sc_freunde(a uuid not null references public.sc_konten on delete cascade, b uuid not null references public.sc_konten on delete cascade, ok boolean not null default false, zeit timestamptz not null default now(), primary key(a,b), check(a<>b));
create unique index sc_freunde_paar on public.sc_freunde(least(a,b),greatest(a,b)); create index sc_freunde_b on public.sc_freunde(b); create index sc_besitz_id on public.sc_besitz(id);
create table public.sc_einladungen(von uuid not null references public.sc_konten on delete cascade, an uuid not null references public.sc_konten on delete cascade, code text not null, zeit timestamptz not null default now(), primary key(von,an));
create index sc_einladungen_an on public.sc_einladungen(an);
alter table public.sc_shop enable row level security; alter table public.sc_besitz enable row level security; alter table public.sc_freunde enable row level security; alter table public.sc_einladungen enable row level security;
revoke all on public.sc_shop, public.sc_besitz, public.sc_freunde, public.sc_einladungen from anon, authenticated;
insert into public.sc_shop(id,preis) values ('s.nova.schuetze',60),('s.nova.raketen',70),('s.nova.imposter',100),('s.nova.spaeh',80),('s.nova.panzer',100),('s.nova.transporter',90),('s.nova.haubitze',120),('s.nova.sturm',200),('s.nova.werfer',150),('s.nova.rail',240),('s.nova.abbau',130),('s.nova.heli',120),('s.nova.luft',130),('s.nova.drohne',90),('s.nova.orbit',120),('s.nova.werkstatt',130),('s.nova.stoer',140),('s.nova.verteiler',100),('s.nova.pionier',210),('s.nova.flamm',140),('s.nova.lenk',260),('s.nova.gunship',280),('s.nova.koloss',350),('s.nova.atlas',220),('s.nova.bomber',200),('s.nova.jagd',140),('s.nova.boot',100),('s.nova.uboot',160),('s.nova.zerst',190),('s.nova.landung',130),('s.nova.traeger',350),('s.nova.zentrale',350),('s.nova.kraftwerk',70),('s.nova.aufbereitung',170),('s.nova.kaserne',80),('s.nova.wachturm',70),('s.nova.fabrik',180),('s.nova.turm',100),('s.nova.radar',140),('s.nova.feuerleit',270),('s.nova.mauer',120),('s.nova.tor',80),('s.nova.mgturm',80),('s.nova.pakturm',110),('s.nova.flakturm',100),('s.nova.werft',150),('s.nova.ionen',350),('s.nova.wetter',350),('s.nova.chrono',320),('s.nova.hangar',150),('s.nova.flugplatz',230),('s.nova.silo',350),('s.nova.kobaltlager',110),('s.nova.titanlager',130),('s.nova.uranlager',150),('s.nova.akw',320),('s.nova.posten',140),('s.nova.bohrturm',80),('s.nova.lazarett',80),('s.nova.funkturm',80),('s.nova.haus',80),('s.schrott.schuetze',60),('s.schrott.raketen',70),('s.schrott.imposter',100),('s.schrott.spaeh',80),('s.schrott.panzer',100),('s.schrott.transporter',90),('s.schrott.haubitze',120),('s.schrott.sturm',200),('s.schrott.werfer',150),('s.schrott.rail',240),('s.schrott.abbau',130),('s.schrott.heli',120),('s.schrott.luft',130),('s.schrott.drohne',90),('s.schrott.orbit',120),('s.schrott.werkstatt',130),('s.schrott.stoer',140),('s.schrott.verteiler',100),('s.schrott.pionier',210),('s.schrott.flamm',140),('s.schrott.lenk',260),('s.schrott.gunship',280),('s.schrott.koloss',350),('s.schrott.atlas',220),('s.schrott.bomber',200),('s.schrott.jagd',140),('s.schrott.boot',100),('s.schrott.uboot',160),('s.schrott.zerst',190),('s.schrott.landung',130),('s.schrott.traeger',350),('s.schrott.zentrale',350),('s.schrott.kraftwerk',70),('s.schrott.aufbereitung',170),('s.schrott.kaserne',80),('s.schrott.wachturm',70),('s.schrott.fabrik',180),('s.schrott.turm',100),('s.schrott.radar',140),('s.schrott.feuerleit',270),('s.schrott.mauer',120),('s.schrott.tor',80),('s.schrott.mgturm',80),('s.schrott.pakturm',110),('s.schrott.flakturm',100),('s.schrott.werft',150),('s.schrott.ionen',350),('s.schrott.wetter',350),('s.schrott.chrono',320),('s.schrott.hangar',150),('s.schrott.flugplatz',230),('s.schrott.silo',350),('s.schrott.kobaltlager',110),('s.schrott.titanlager',130),('s.schrott.uranlager',150),('s.schrott.akw',320),('s.schrott.posten',140),('s.schrott.bohrturm',80),('s.schrott.lazarett',80),('s.schrott.funkturm',80),('s.schrott.haus',80),('s.burg.schuetze',60),('s.burg.raketen',70),('s.burg.imposter',100),('s.burg.spaeh',80),('s.burg.panzer',100),('s.burg.transporter',90),('s.burg.haubitze',120),('s.burg.sturm',200),('s.burg.werfer',150),('s.burg.rail',240),('s.burg.abbau',130),('s.burg.heli',120),('s.burg.luft',130),('s.burg.drohne',90),('s.burg.orbit',120),('s.burg.werkstatt',130),('s.burg.stoer',140),('s.burg.verteiler',100),('s.burg.pionier',210),('s.burg.flamm',140),('s.burg.lenk',260),('s.burg.gunship',280),('s.burg.koloss',350),('s.burg.atlas',220),('s.burg.bomber',200),('s.burg.jagd',140),('s.burg.boot',100),('s.burg.uboot',160),('s.burg.zerst',190),('s.burg.landung',130),('s.burg.traeger',350),('s.burg.zentrale',350),('s.burg.kraftwerk',70),('s.burg.aufbereitung',170),('s.burg.kaserne',80),('s.burg.wachturm',70),('s.burg.fabrik',180),('s.burg.turm',100),('s.burg.radar',140),('s.burg.feuerleit',270),('s.burg.mauer',120),('s.burg.tor',80),('s.burg.mgturm',80),('s.burg.pakturm',110),('s.burg.flakturm',100),('s.burg.werft',150),('s.burg.ionen',350),('s.burg.wetter',350),('s.burg.chrono',320),('s.burg.hangar',150),('s.burg.flugplatz',230),('s.burg.silo',350),('s.burg.kobaltlager',110),('s.burg.titanlager',130),('s.burg.uranlager',150),('s.burg.akw',320),('s.burg.posten',140),('s.burg.bohrturm',80),('s.burg.lazarett',80),('s.burg.funkturm',80),('s.burg.haus',80),('a.stern',80),('a.kristall',120),('a.blitz',120),('a.flamme',160),('a.panzer',200),('a.jet',240),('a.zahnrad',160),('a.rakete',240),('a.atom',300),('a.auge',300),('a.mond',200),('a.krone',600),('r.niet',120),('r.gold',400),('r.neon',450),('r.dorn',350),('r.lorbeer',500),('r.glut',700),('r.polar',800),('h.nacht',120),('h.karte1',150),('h.karte8',150),('h.karte12',150),('h.netz',250),('h.lava',350),('h.sterne',450),('h.pilz',500),('h.nord',600),('t.sand',60),('t.fahrer',100),('t.nacht',150),('t.see',150),('t.luft',200),('t.faust',250),('t.baron',350),('t.atom',500),('t.legende',1000),('f.petrol',100),('f.sand',100),('f.rost',150),('f.gold',400),('f.glut',500),('f.regen',900);
update public.sc_konten set credits=500+least(siege*40,2000);

-- Credits gutschreiben, höchstens 1200 am Tag
create function public.sc_gut(p_id uuid,p_n int) returns int language plpgsql security definer set search_path='' as $$
declare h int; n int; begin
 select case when tag=current_date then heute else 0 end into h from public.sc_konten where id=p_id for update;
 n:=least(greatest(coalesce(p_n,0),0),greatest(1200-coalesce(h,0),0));
 update public.sc_konten set credits=credits+n,heute=h+n,tag=current_date where id=p_id; return n; end $$;
create or replace function public.sc_profil(p_id uuid) returns jsonb language sql stable security definer set search_path to '' as $$
 select jsonb_build_object('name',k.name,'spiele',k.spiele,'siege',k.siege,'mp_spiele',k.mp_spiele,'mp_siege',k.mp_siege,'kills',k.kills,'lithium',k.lithium,'zeit',k.zeit,
 'sg',jsonb_build_array(coalesce(k.werte->'sg0','0'),coalesce(k.werte->'sg1','0'),coalesce(k.werte->'sg2','0'),coalesce(k.werte->'sg3','0')),
 'zeigen',k.zeigen,'credits',k.credits,'deko',k.deko,'skins',k.skins,'geschenk',k.geschenk is distinct from current_date,'seit',k.erstellt::date,'abz',coalesce(k.werte->'abz','0'),'welle',coalesce(k.werte->'welle','0'),
 'besitz',coalesce((select jsonb_agg(b.id) from public.sc_besitz b where b.konto=k.id),'[]'::jsonb),
 'staende',coalesce((select jsonb_object_agg(s.art,s.stand) from public.sc_staende s where s.konto=k.id and s.daten is not null),'{}'::jsonb)) from public.sc_konten k where k.id=p_id $$;
create or replace function public.sc_ergebnis2(p_token text,p_mp boolean,p_sieg boolean,p_kills int,p_lithium int,p_zeit int,p_grad int) returns jsonb language plpgsql security definer set search_path to '' as $$
declare i uuid:=public.sc_wer(p_token); k text:='sg'||p_grad; frei boolean; n int:=0; r jsonb; begin
 if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 select letztes is null or letztes<now()-interval '45 seconds' into frei from public.sc_konten where id=i for update;
 if frei then
  if p_sieg and not coalesce(p_mp,false) and p_grad between 0 and 3 then
   update public.sc_konten set werte=jsonb_set(werte,array[k],to_jsonb(coalesce((werte->>k)::numeric,0)+1)) where id=i; end if;
  if coalesce(p_zeit,0)>=60 then
   n:=least(greatest(coalesce(p_kills,0),0),200)/5+least(p_zeit/60,40)+case when p_sieg then case when p_mp then 150 when p_grad=3 then 180 when p_grad=2 then 130 when p_grad=1 then 90 else 60 end else 10 end;
   n:=public.sc_gut(i,n); end if;
 end if;
 r:=public.sc_ergebnis(p_token,p_mp,p_sieg,p_kills,p_lithium,p_zeit); return r||jsonb_build_object('plus',n); end $$;
create or replace function public.sc_werte(p_token text,p_plus jsonb) returns jsonb language plpgsql security definer set search_path to '' as $$
declare i uuid:=public.sc_wer(p_token); w jsonb; v jsonb; k text; n numeric; a numeric; g int:=0; begin
 if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 select werte into w from public.sc_konten where id=i for update; v:=w;
 if jsonb_typeof(p_plus)='object' then
  foreach k in array array['roll','panzer','gebaeude','schiffe','flieger','sw','fang','elite','lager','huegel','siege','koop','mauer','karten','welle','abz','ausb','kamp'] loop
   if jsonb_typeof(p_plus->k)='number' then
    n:=least(greatest(floor((p_plus->>k)::numeric),0),5000); a:=coalesce((w->>k)::numeric,0);
    w:=jsonb_set(w,array[k],to_jsonb(case when k='ausb' then greatest(a,least(n,1)) when k='kamp' then greatest(a,least(n,27)) when k in('welle','abz') then greatest(a,least(n,999)) else least(a+n,10000000) end));
   end if; end loop;
  update public.sc_konten set werte=w where id=i;
  g:=60*greatest(coalesce((w->>'kamp')::int,0)-coalesce((v->>'kamp')::int,0),0)+100*greatest(coalesce((w->>'ausb')::int,0)-coalesce((v->>'ausb')::int,0),0)
   +25*least(greatest(coalesce((w->>'abz')::int,0)-coalesce((v->>'abz')::int,0),0),20)+15*least(greatest(coalesce((w->>'lager')::int,0)-coalesce((v->>'lager')::int,0),0),20);
  if g>0 then g:=public.sc_gut(i,g); end if; end if;
 return jsonb_build_object('werte',w,'plus',g,'credits',(select credits from public.sc_konten where id=i)); end $$;
create or replace function public.sc_bestenliste(p_art text) returns jsonb language sql stable security definer set search_path to '' as $$
 select coalesce(jsonb_agg(jsonb_build_object('name',name,'wert',wert,'deko',deko) order by wert desc,name),'[]'::jsonb) from (
  select name,deko,case when p_art='siege' then siege when p_art='mp_siege' then mp_siege when p_art='kills' then kills when p_art in('welle','abz','sg0','sg1','sg2','sg3') then coalesce((werte->>p_art)::bigint,0) else 0 end as wert
  from public.sc_konten where zeigen order by 3 desc,1 limit 20) t where wert>0 $$;
create or replace function public.sc_rangliste() returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('name',name,'mp_siege',mp_siege,'siege',siege,'kills',kills)),'[]'::jsonb) from (select * from public.sc_konten where spiele>0 and zeigen order by mp_siege desc,siege desc,kills desc limit 20) t $$;
create function public.sc_zeigen(p_token text,p_an boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 update public.sc_konten set zeigen=coalesce(p_an,true) where id=i; return jsonb_build_object('zeigen',coalesce(p_an,true)); end $$;
create function public.sc_geschenk(p_token text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); n int; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 update public.sc_konten set geschenk=current_date,credits=credits+75 where id=i and geschenk is distinct from current_date; get diagnostics n=row_count;
 return jsonb_build_object('plus',n*75,'profil',public.sc_profil(i)); end $$;
-- set.<stil> kauft alles, was von einem Stil noch fehlt, mit 40 % Rabatt
create function public.sc_kaufen(p_token text,p_id text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); p int; c int; ids text[]; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 select credits into c from public.sc_konten where id=i for update;
 if p_id in('set.nova','set.schrott','set.burg') then
  select array_agg(s.id),ceil(sum(s.preis)*0.6) into ids,p from public.sc_shop s where s.id like 's.'||split_part(p_id,'.',2)||'.%' and not exists(select 1 from public.sc_besitz b where b.konto=i and b.id=s.id);
 else select array[s.id],s.preis into ids,p from public.sc_shop s where s.id=p_id and not exists(select 1 from public.sc_besitz b where b.konto=i and b.id=s.id); end if;
 if ids is null or p is null then return jsonb_build_object('fehler','schon'); end if;
 if c<p then return jsonb_build_object('fehler','arm'); end if;
 update public.sc_konten set credits=credits-p where id=i; insert into public.sc_besitz(konto,id) select i,unnest(ids);
 return jsonb_build_object('profil',public.sc_profil(i)); end $$;
-- Ausrüsten: nur was einem gehört, der Rest fällt weg. a r h t f sind Bild, Rahmen, Hintergrund, Titel, Farbe
create function public.sc_tragen(p_token text,p_skins jsonb,p_deko jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 if jsonb_typeof(p_skins)='object' then update public.sc_konten set skins=coalesce((select jsonb_object_agg(e.key,e.value) from jsonb_each_text(p_skins) e join public.sc_besitz b on b.konto=i and b.id='s.'||e.value||'.'||e.key),'{}'::jsonb) where id=i; end if;
 if jsonb_typeof(p_deko)='object' then update public.sc_konten set deko=coalesce((select jsonb_object_agg(e.key,e.value) from jsonb_each_text(p_deko) e join public.sc_besitz b on b.konto=i and b.id=e.value where e.key in('a','r','h','t','f') and left(e.value,2)=e.key||'.'),'{}'::jsonb) where id=i; end if;
 return jsonb_build_object('profil',public.sc_profil(i)); end $$;

-- Freunde
create function public.sc_status(p_da timestamptz,p_lage text) returns text language sql stable set search_path='' as $$
 select case when p_lage='on' and p_da>now()-interval '70 seconds' then 'on' when p_lage in('on','weg') and p_da>now()-interval '170 seconds' then 'weg' else 'off' end $$;
create function public.sc_freunde_liste(p_token text) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 return jsonb_build_object(
  'freunde',(select coalesce(jsonb_agg(jsonb_build_object('name',k.name,'deko',k.deko,'status',public.sc_status(k.da,k.lage),'wo',case when public.sc_status(k.da,k.lage)='off' then '' else k.wo end,'da',floor(extract(epoch from now()-k.da)))),'[]'::jsonb) from public.sc_freunde f join public.sc_konten k on k.id=case when f.a=i then f.b else f.a end where f.ok and i in(f.a,f.b)),
  'rein',(select coalesce(jsonb_agg(jsonb_build_object('name',k.name,'deko',k.deko) order by f.zeit),'[]'::jsonb) from public.sc_freunde f join public.sc_konten k on k.id=f.a where not f.ok and f.b=i),
  'raus',(select coalesce(jsonb_agg(jsonb_build_object('name',k.name,'deko',k.deko) order by f.zeit),'[]'::jsonb) from public.sc_freunde f join public.sc_konten k on k.id=f.b where not f.ok and f.a=i)); end $$;
create function public.sc_freund_anfrage(p_token text,p_name text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); j uuid; f public.sc_freunde; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 select id into j from public.sc_konten where schluessel=lower(btrim(coalesce(p_name,'')));
 if j is null then return jsonb_build_object('fehler','unbekannt'); end if; if j=i then return jsonb_build_object('fehler','selbst'); end if;
 select * into f from public.sc_freunde where (a=i and b=j) or (a=j and b=i) for update;
 if found then if f.ok then return jsonb_build_object('fehler','schon'); end if; if f.a=i then return jsonb_build_object('fehler','wartet'); end if;
  update public.sc_freunde set ok=true,zeit=now() where a=f.a and b=f.b; return jsonb_build_object('ok','freund'); end if;
 if (select count(*) from public.sc_freunde where a=i and not ok)>=30 or (select count(*) from public.sc_freunde where i in(a,b) and ok)>=200 or (select count(*) from public.sc_freunde where b=j and not ok)>=100 then return jsonb_build_object('fehler','voll'); end if;
 insert into public.sc_freunde(a,b) values(i,j) on conflict do nothing; return jsonb_build_object('ok','gesendet'); end $$;
create function public.sc_freund_antwort(p_token text,p_name text,p_ja boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); j uuid; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 select id into j from public.sc_konten where schluessel=lower(btrim(coalesce(p_name,'')));
 if p_ja then update public.sc_freunde set ok=true,zeit=now() where a=j and b=i and not ok; else delete from public.sc_freunde where a=j and b=i and not ok; end if;
 return jsonb_build_object('ok',true); end $$;
create function public.sc_freund_weg(p_token text,p_name text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); j uuid; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 select id into j from public.sc_konten where schluessel=lower(btrim(coalesce(p_name,'')));
 delete from public.sc_freunde where (a=i and b=j) or (a=j and b=i and ok); delete from public.sc_einladungen where (von=i and an=j) or (von=j and an=i); return jsonb_build_object('ok',true); end $$;
create function public.sc_freund_profil(p_token text,p_name text) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); j uuid; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 select k.id into j from public.sc_konten k where k.schluessel=lower(btrim(coalesce(p_name,''))) and exists(select 1 from public.sc_freunde f where f.ok and ((f.a=i and f.b=k.id) or (f.a=k.id and f.b=i)));
 if j is null then return jsonb_build_object('fehler','unbekannt'); end if;
 return jsonb_build_object('profil',(public.sc_profil(j)-'credits'-'staende'-'geschenk'-'zeigen'-'besitz')||(select jsonb_build_object('status',public.sc_status(k.da,k.lage),'wo',case when public.sc_status(k.da,k.lage)='off' then '' else k.wo end,'da',floor(extract(epoch from now()-k.da)),'anz',(select count(*) from public.sc_besitz b where b.konto=j and b.id like 's.%')) from public.sc_konten k where k.id=j)); end $$;
create function public.sc_einladen(p_token text,p_name text,p_code text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); j uuid; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; if coalesce(p_code,'') !~ '^[A-Z]{4}$' then return jsonb_build_object('fehler','code'); end if;
 select k.id into j from public.sc_konten k where k.schluessel=lower(btrim(coalesce(p_name,''))) and exists(select 1 from public.sc_freunde f where f.ok and ((f.a=i and f.b=k.id) or (f.a=k.id and f.b=i)));
 if j is null then return jsonb_build_object('fehler','unbekannt'); end if;
 insert into public.sc_einladungen(von,an,code) values(i,j,p_code) on conflict(von,an) do update set code=excluded.code,zeit=now(); return jsonb_build_object('ok',true); end $$;
create function public.sc_einladung_weg(p_token text,p_name text) returns void language sql security definer set search_path='' as $$
 delete from public.sc_einladungen where an=public.sc_wer(p_token) and von=(select id from public.sc_konten where schluessel=lower(btrim(coalesce(p_name,'')))) $$;
-- Lebenszeichen: merkt sich, ob man da ist, und bringt Einladungen und Anfragen mit
create function public.sc_puls(p_token text,p_lage text,p_wo text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 update public.sc_konten set da=now(),lage=case when p_lage in('on','weg','off') then p_lage else 'on' end,wo=case when p_wo in('Einsatz','Open World','Kampagne','Mehrspieler','Menü') then p_wo else '' end where id=i;
 return jsonb_build_object('anfragen',(select coalesce(jsonb_agg(k.name),'[]'::jsonb) from public.sc_freunde f join public.sc_konten k on k.id=f.a where f.b=i and not f.ok),
  'einl',(select coalesce(jsonb_agg(jsonb_build_object('name',k.name,'code',e.code,'z',floor(extract(epoch from e.zeit))) order by e.zeit desc),'[]'::jsonb) from public.sc_einladungen e join public.sc_konten k on k.id=e.von where e.an=i and e.zeit>now()-interval '5 minutes'),
  'on',(select count(*) from public.sc_freunde f join public.sc_konten k on k.id=case when f.a=i then f.b else f.a end where f.ok and i in(f.a,f.b) and public.sc_status(k.da,k.lage)='on')); end $$;
revoke execute on function public.sc_gut(uuid,int),public.sc_profil(uuid),public.sc_status(timestamptz,text),public.sc_zeigen(text,boolean),public.sc_geschenk(text),public.sc_kaufen(text,text),public.sc_tragen(text,jsonb,jsonb),public.sc_freunde_liste(text),public.sc_freund_anfrage(text,text),public.sc_freund_antwort(text,text,boolean),public.sc_freund_weg(text,text),public.sc_freund_profil(text,text),public.sc_einladen(text,text,text),public.sc_einladung_weg(text,text),public.sc_puls(text,text,text) from public,anon,authenticated;
grant execute on function public.sc_zeigen(text,boolean),public.sc_geschenk(text),public.sc_kaufen(text,text),public.sc_tragen(text,jsonb,jsonb),public.sc_freunde_liste(text),public.sc_freund_anfrage(text,text),public.sc_freund_antwort(text,text,boolean),public.sc_freund_weg(text,text),public.sc_freund_profil(text,text),public.sc_einladen(text,text,text),public.sc_einladung_weg(text,text),public.sc_puls(text,text,text) to anon;

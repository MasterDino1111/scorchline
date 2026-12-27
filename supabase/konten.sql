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

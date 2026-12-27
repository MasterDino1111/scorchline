-- ===== Aufträge, Clans, Ranglistenspiele =====
alter table public.sc_konten add column if not exists rp int not null default 800, add column if not exists rspiele int not null default 0, add column if not exists rsiege int not null default 0, add column if not exists rhoch int not null default 800;
create table public.sc_auftrag_pool(id text primary key, art text not null check(art in('t','w')), feld text not null, ziel int not null, credits int not null, text text not null);
insert into public.sc_auftrag_pool values
('t1','t','panzer',20,60,'Zerstöre 20 Fahrzeuge'),('t2','t','gebaeude',8,60,'Zerstöre 8 Gebäude'),('t3','t','siege',1,80,'Gewinne eine Runde'),('t4','t','kills',40,60,'Vernichte 40 Feinde'),
('t5','t','flieger',4,60,'Schiesse 4 Flieger ab'),('t6','t','mine',10,50,'Lege 10 Minen oder Sprengfallen'),('t7','t','roll',5,50,'Überrolle 5 feindliche Trupps'),('t8','t','spiele',2,50,'Spiele 2 Runden zu Ende'),
('t9','t','lithium',15000,60,'Fördere 15''000 Lithium'),('t10','t','fang',2,50,'Besetze 2 neutrale Gebäude'),('t11','t','mauer',25,40,'Baue 25 Mauern'),('t12','t','elite',2,60,'Mache 2 Einheiten zu Elite'),
('w1','w','panzer',150,250,'Zerstöre 150 Fahrzeuge'),('w2','w','gebaeude',60,250,'Zerstöre 60 Gebäude'),('w3','w','siege',6,300,'Gewinne 6 Runden'),('w4','w','rspiele',3,250,'Spiele 3 Ranglistenspiele'),
('w5','w','sw',5,200,'Feuere 5 Superwaffen ab'),('w6','w','kills',400,250,'Vernichte 400 Feinde'),('w7','w','lager',4,250,'Zerstöre 4 Feindlager in der Open World'),('w8','w','minek',15,200,'Triff 15 Feinde mit Minen');
create table public.sc_auftrag(konto uuid not null references public.sc_konten on delete cascade, art text not null, ab date not null, basis jsonb not null, geholt text[] not null default '{}', primary key(konto,art));
create function public.sc_zaehler(p_id uuid) returns jsonb language sql stable security definer set search_path='' as $$
 select k.werte||jsonb_build_object('spiele',k.spiele,'siege',k.siege,'kills',k.kills,'lithium',k.lithium,'rspiele',k.rspiele) from public.sc_konten k where k.id=p_id $$;
create function public.sc_auf_neu(p_id uuid) returns void language sql security definer set search_path='' as $$
 insert into public.sc_auftrag as a(konto,art,ab,basis) select p_id,x.art,x.ab,public.sc_zaehler(p_id) from (values('t',current_date),('w',date_trunc('week',current_date)::date)) x(art,ab)
 where not exists(select 1 from public.sc_auftrag q where q.konto=p_id and q.art=x.art and q.ab=x.ab)
 on conflict(konto,art) do update set ab=excluded.ab,basis=excluded.basis,geholt='{}' where a.ab<>excluded.ab $$;
create function public.sc_auf_liste(p_id uuid) returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',q.id,'art',q.art,'text',q.text,'ziel',q.ziel,'credits',q.credits,'stand',q.st,'fertig',q.st>=q.ziel,'geholt',q.g) order by q.art,q.nr),'[]'::jsonb) from (
  select p.*,a.geholt@>array[p.id] as g,least(p.ziel,greatest(coalesce((public.sc_zaehler(p_id)->>p.feld)::numeric,0)-coalesce((a.basis->>p.feld)::numeric,0),0))::int as st,row_number() over(partition by p.art order by md5(a.ab::text||p.id)) as nr
  from public.sc_auftrag a join public.sc_auftrag_pool p on p.art=a.art where a.konto=p_id) q where q.nr<=3 $$;
create function public.sc_auftraege(p_token text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; perform public.sc_auf_neu(i);
 return jsonb_build_object('liste',public.sc_auf_liste(i),'tag',floor(extract(epoch from (current_date+1)::timestamptz-now())),'woche',floor(extract(epoch from (date_trunc('week',current_date)+interval '7 days')::timestamptz-now()))); end $$;
create function public.sc_auftrag_holen(p_token text,p_id text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); c int; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 perform 1 from public.sc_konten where id=i for update; perform public.sc_auf_neu(i);
 select (x->>'credits')::int into c from jsonb_array_elements(public.sc_auf_liste(i)) x where x->>'id'=p_id and (x->>'fertig')::boolean and not (x->>'geholt')::boolean;
 if c is null then return jsonb_build_object('fehler','offen'); end if;
 update public.sc_auftrag a set geholt=geholt||p_id where konto=i and art=left(p_id,1); update public.sc_konten set credits=credits+c where id=i; perform public.sc_clan_punkte(i,c/5);
 return jsonb_build_object('plus',c,'profil',public.sc_profil(i),'liste',public.sc_auf_liste(i)); end $$;

-- ---- Clans ----
create table public.sc_clans(id uuid primary key default gen_random_uuid(), name text not null, kuerzel text not null, wappen jsonb not null default '{}', offen boolean not null default true, spruch text not null default '', punkte bigint not null default 0, erstellt timestamptz not null default now());
create unique index sc_clans_n on public.sc_clans(lower(name)); create unique index sc_clans_k on public.sc_clans(upper(kuerzel)); create index sc_clans_p on public.sc_clans(punkte desc);
create table public.sc_clan_mit(konto uuid primary key references public.sc_konten on delete cascade, clan uuid not null references public.sc_clans on delete cascade, rolle text not null default 'mit' check(rolle in('chef','vize','mit')), punkte bigint not null default 0, seit timestamptz not null default now());
create index sc_clan_mit_c on public.sc_clan_mit(clan);
create table public.sc_clan_bitte(konto uuid not null references public.sc_konten on delete cascade, clan uuid not null references public.sc_clans on delete cascade, zeit timestamptz not null default now(), primary key(konto,clan)); create index sc_clan_bitte_c on public.sc_clan_bitte(clan);
create table public.sc_clan_chat(id bigint generated always as identity primary key, clan uuid not null references public.sc_clans on delete cascade, konto uuid references public.sc_konten on delete set null, text text not null, zeit timestamptz not null default now()); create index sc_clan_chat_c on public.sc_clan_chat(clan,id); create index sc_clan_chat_k on public.sc_clan_chat(konto);
-- Ohne Mitglieder verschwindet der Clan, ohne Chef rückt jemand nach
create function public.sc_clan_folge() returns trigger language plpgsql security definer set search_path='' as $$
begin if not exists(select 1 from public.sc_clan_mit where clan=old.clan) then delete from public.sc_clans where id=old.clan;
 elsif not exists(select 1 from public.sc_clan_mit where clan=old.clan and rolle='chef') then update public.sc_clan_mit set rolle='chef' where konto=(select konto from public.sc_clan_mit where clan=old.clan order by rolle='vize' desc,punkte desc,seit limit 1); end if; return null; end $$;
create trigger sc_clan_folge after delete on public.sc_clan_mit for each row execute function public.sc_clan_folge();
create function public.sc_clan_punkte(p_id uuid,p_n int) returns void language plpgsql security definer set search_path='' as $$
declare c uuid; begin if p_n>0 then update public.sc_clan_mit set punkte=punkte+p_n where konto=p_id returning clan into c; if c is not null then update public.sc_clans set punkte=punkte+p_n where id=c; end if; end if; end $$;
create or replace function public.sc_gut(p_id uuid,p_n int) returns int language plpgsql security definer set search_path='' as $$
declare h int; n int; begin
 select case when tag=current_date then heute else 0 end into h from public.sc_konten where id=p_id for update;
 n:=least(greatest(coalesce(p_n,0),0),greatest(1200-coalesce(h,0),0));
 update public.sc_konten set credits=credits+n,heute=h+n,tag=current_date where id=p_id; perform public.sc_clan_punkte(p_id,n/5); return n; end $$;
create function public.sc_wappen(p jsonb) returns jsonb language sql immutable set search_path='' as $$
 select jsonb_build_object('f',least(greatest(coalesce(case when jsonb_typeof(p->'f')='number' then floor((p->>'f')::numeric) end,0),0),5)::int,'s',least(greatest(coalesce(case when jsonb_typeof(p->'s')='number' then floor((p->>'s')::numeric) end,0),0),15)::int,
 'a',least(greatest(coalesce(case when jsonb_typeof(p->'a')='number' then floor((p->>'a')::numeric) end,0),0),11)::int,'b',least(greatest(coalesce(case when jsonb_typeof(p->'b')='number' then floor((p->>'b')::numeric) end,1),0),11)::int) $$;
create function public.sc_clan_von(p_clan uuid,p_ich uuid) returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('id',c.id,'name',c.name,'kuerzel',c.kuerzel,'wappen',c.wappen,'offen',c.offen,'spruch',c.spruch,'punkte',c.punkte,'platz',(select count(*)+1 from public.sc_clans o where o.punkte>c.punkte),
 'rolle',(select rolle from public.sc_clan_mit where konto=p_ich and clan=c.id),
 'mit',(select jsonb_agg(jsonb_build_object('name',k.name,'deko',k.deko,'rolle',m.rolle,'punkte',m.punkte,'rp',k.rp,'rsp',k.rspiele,'st',public.sc_status(k.da,k.lage),'ich',k.id=p_ich) order by m.rolle='chef' desc,m.rolle='vize' desc,m.punkte desc,k.name) from public.sc_clan_mit m join public.sc_konten k on k.id=m.konto where m.clan=c.id),
 'bitten',case when exists(select 1 from public.sc_clan_mit where konto=p_ich and clan=c.id and rolle in('chef','vize')) then (select coalesce(jsonb_agg(k.name order by b.zeit),'[]'::jsonb) from public.sc_clan_bitte b join public.sc_konten k on k.id=b.konto where b.clan=c.id) else '[]'::jsonb end) from public.sc_clans c where c.id=p_clan $$;
create function public.sc_clan(p_token text) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); c uuid; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; select clan into c from public.sc_clan_mit where konto=i;
 return jsonb_build_object('clan',case when c is not null then public.sc_clan_von(c,i) end,'bitten',(select coalesce(jsonb_agg(clan),'[]'::jsonb) from public.sc_clan_bitte where konto=i)); end $$;
create function public.sc_clan_liste(p_such text) returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(t) order by t.punkte desc,t.name),'[]'::jsonb) from (select c.id,c.name,c.kuerzel,c.wappen,c.offen,c.spruch,c.punkte,(select count(*) from public.sc_clan_mit m where m.clan=c.id) as n from public.sc_clans c
 where coalesce(p_such,'')='' or position(lower(left(p_such,20)) in lower(c.name))>0 or upper(c.kuerzel)=upper(left(p_such,4)) order by c.punkte desc,c.name limit 30) t $$;
create function public.sc_clan_neu(p_token text,p_name text,p_kuerzel text,p_wappen jsonb,p_offen boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); c uuid; n text:=regexp_replace(btrim(coalesce(p_name,'')),'\s+',' ','g'); q text:=upper(btrim(coalesce(p_kuerzel,''))); g int; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 if n!~'^[A-Za-z0-9ÄÖÜäöüéèàç .-]{3,18}$' then return jsonb_build_object('fehler','name'); end if; if q!~'^[A-Z0-9ÄÖÜ]{2,4}$' then return jsonb_build_object('fehler','kuerzel'); end if;
 select credits into g from public.sc_konten where id=i for update; if exists(select 1 from public.sc_clan_mit where konto=i) then return jsonb_build_object('fehler','schon'); end if;
 if g<200 then return jsonb_build_object('fehler','arm'); end if;
 begin insert into public.sc_clans(name,kuerzel,wappen,offen) values(n,q,public.sc_wappen(p_wappen),coalesce(p_offen,true)) returning id into c; exception when unique_violation then return jsonb_build_object('fehler','vergeben'); end;
 update public.sc_konten set credits=credits-200 where id=i; insert into public.sc_clan_mit(konto,clan,rolle) values(i,c,'chef'); delete from public.sc_clan_bitte where konto=i;
 return jsonb_build_object('clan',public.sc_clan_von(c,i),'profil',public.sc_profil(i)); end $$;
create function public.sc_clan_rein(p_konto uuid,p_clan uuid) returns text language plpgsql security definer set search_path='' as $$
begin perform 1 from public.sc_clans where id=p_clan for update; if not found then return 'weg'; end if; if exists(select 1 from public.sc_clan_mit where konto=p_konto) then return 'schon'; end if;
 if (select count(*) from public.sc_clan_mit where clan=p_clan)>=30 then return 'voll'; end if;
 insert into public.sc_clan_mit(konto,clan) values(p_konto,p_clan) on conflict do nothing; delete from public.sc_clan_bitte where konto=p_konto;
 insert into public.sc_clan_chat(clan,konto,text) values(p_clan,null,(select name from public.sc_konten where id=p_konto)||' ist dem Clan beigetreten'); return ''; end $$;
create function public.sc_clan_beitreten(p_token text,p_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); o boolean; f text; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; select offen into o from public.sc_clans where id=p_id; if o is null then return jsonb_build_object('fehler','weg'); end if;
 if exists(select 1 from public.sc_clan_mit where konto=i) then return jsonb_build_object('fehler','schon'); end if;
 if o then f:=public.sc_clan_rein(i,p_id); if f<>'' then return jsonb_build_object('fehler',f); end if; return jsonb_build_object('clan',public.sc_clan_von(p_id,i)); end if;
 if (select count(*) from public.sc_clan_bitte where konto=i)>=5 then return jsonb_build_object('fehler','viele'); end if;
 insert into public.sc_clan_bitte(konto,clan) values(i,p_id) on conflict do nothing; return jsonb_build_object('bitte',true); end $$;
create function public.sc_clan_antwort(p_token text,p_name text,p_ja boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); c uuid; z uuid; f text:=''; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; select clan into c from public.sc_clan_mit where konto=i and rolle in('chef','vize'); if c is null then return jsonb_build_object('fehler','recht'); end if;
 select b.konto into z from public.sc_clan_bitte b join public.sc_konten k on k.id=b.konto where b.clan=c and lower(k.name)=lower(p_name); if z is null then return jsonb_build_object('fehler','weg','clan',public.sc_clan_von(c,i)); end if;
 if p_ja then f:=public.sc_clan_rein(z,c); end if; delete from public.sc_clan_bitte where konto=z and clan=c; return jsonb_build_object('fehler',nullif(f,''),'clan',public.sc_clan_von(c,i)); end $$;
create function public.sc_clan_raus(p_token text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); c uuid; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; select clan into c from public.sc_clan_mit where konto=i; if c is null then return jsonb_build_object('ok',true); end if;
 perform 1 from public.sc_clans where id=c for update; delete from public.sc_clan_mit where konto=i;
 if exists(select 1 from public.sc_clans where id=c) then
  insert into public.sc_clan_chat(clan,konto,text) values(c,null,(select name from public.sc_konten where id=i)||' hat den Clan verlassen'); end if; return jsonb_build_object('ok',true); end $$;
create function public.sc_clan_rolle(p_token text,p_name text,p_was text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); c uuid; r text; z uuid; q text; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; select clan,rolle into c,r from public.sc_clan_mit where konto=i; if c is null then return jsonb_build_object('fehler','recht'); end if;
 perform 1 from public.sc_clans where id=c for update; select m.konto,m.rolle into z,q from public.sc_clan_mit m join public.sc_konten k on k.id=m.konto where m.clan=c and lower(k.name)=lower(p_name);
 if z is null or z=i or q='chef' or not (r='chef' or r='vize' and p_was='weg' and q='mit') then return jsonb_build_object('fehler','recht','clan',public.sc_clan_von(c,i)); end if;
 if p_was='weg' then delete from public.sc_clan_mit where konto=z; elsif p_was in('vize','mit') then update public.sc_clan_mit set rolle=p_was where konto=z; elsif p_was='chef' then update public.sc_clan_mit set rolle='vize' where konto=i; update public.sc_clan_mit set rolle='chef' where konto=z; end if;
 return jsonb_build_object('clan',public.sc_clan_von(c,i)); end $$;
create function public.sc_clan_aendern(p_token text,p_wappen jsonb,p_offen boolean,p_spruch text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); c uuid; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; select clan into c from public.sc_clan_mit where konto=i and rolle='chef'; if c is null then return jsonb_build_object('fehler','recht'); end if;
 update public.sc_clans set wappen=case when p_wappen is null then wappen else public.sc_wappen(p_wappen) end,offen=coalesce(p_offen,offen),spruch=coalesce(left(regexp_replace(btrim(p_spruch),'[[:cntrl:]<>]','','g'),80),spruch) where id=c; return jsonb_build_object('clan',public.sc_clan_von(c,i)); end $$;
create function public.sc_clan_chat(p_token text,p_seit bigint) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); c uuid; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; select clan into c from public.sc_clan_mit where konto=i; if c is null then return jsonb_build_object('fehler','recht'); end if;
 return jsonb_build_object('n',(select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'name',t.name,'deko',t.deko,'text',t.text,'z',floor(extract(epoch from t.zeit)),'ich',t.konto=i) order by t.id),'[]'::jsonb) from (select h.*,k.name,k.deko from public.sc_clan_chat h left join public.sc_konten k on k.id=h.konto where h.clan=c and h.id>coalesce(p_seit,0) order by h.id desc limit 60) t),
 'ab',(select coalesce(min(id),0) from (select id from public.sc_clan_chat where clan=c order by id desc limit 60) q),'ids',(select coalesce(jsonb_agg(id),'[]'::jsonb) from (select id from public.sc_clan_chat where clan=c order by id desc limit 60) q)); end $$;
create function public.sc_clan_sagen(p_token text,p_text text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); c uuid; t text:=left(regexp_replace(btrim(coalesce(p_text,'')),'[[:cntrl:]]+',' ','g'),200); begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; select clan into c from public.sc_clan_mit where konto=i for update; if c is null then return jsonb_build_object('fehler','recht'); end if;
 if t='' then return jsonb_build_object('fehler','leer'); end if; if (select count(*) from public.sc_clan_chat where konto=i and zeit>now()-interval '10 seconds')>=5 then return jsonb_build_object('fehler','schnell'); end if;
 insert into public.sc_clan_chat(clan,konto,text) values(c,i,t); delete from public.sc_clan_chat where clan=c and id<(select min(id) from (select id from public.sc_clan_chat where clan=c order by id desc limit 150) q); return jsonb_build_object('ok',true); end $$;
create function public.sc_clan_loeschen(p_token text,p_id bigint) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); c uuid; r text; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; select clan,rolle into c,r from public.sc_clan_mit where konto=i;
 delete from public.sc_clan_chat where id=p_id and clan=c and (konto=i or r in('chef','vize')); return jsonb_build_object('ok',true); end $$;

-- ---- Ranglistenspiele ----
create table public.sc_match(id uuid primary key default gen_random_uuid(), a uuid not null references public.sc_konten on delete cascade, b uuid references public.sc_konten on delete cascade, code text not null, karte int not null, ra int not null, rb int not null, ea boolean, eb boolean, zeit timestamptz not null default now(), gemeldet timestamptz, fertig boolean not null default false, da int, db int);
create index sc_match_a on public.sc_match(a,fertig); create index sc_match_b on public.sc_match(b,fertig);
create table public.sc_suche(konto uuid primary key references public.sc_konten on delete cascade, rp int not null, seit timestamptz not null default now(), puls timestamptz not null default now(), match uuid references public.sc_match on delete set null); create index sc_suche_m on public.sc_suche(match);
create function public.sc_rang_zahl(p_id uuid,p_sieg boolean,p_geg int,p_k int) returns int language plpgsql security definer set search_path='' as $$
declare r int; s int; d int; begin select rp,rspiele into r,s from public.sc_konten where id=p_id for update;
 d:=round((case when s<8 then p_k*1.5 else p_k end)*((case when p_sieg then 1 else 0 end)-1/(1+power(10::numeric,(p_geg-r)/400.0)))); if p_sieg then d:=greatest(d,4); else d:=least(d,-1); if r<1000 then d:=ceil(d*0.6); end if; end if; d:=greatest(d,-r);
 update public.sc_konten set rp=rp+d,rhoch=greatest(rhoch,rp+d),rspiele=rspiele+1,rsiege=rsiege+case when p_sieg then 1 else 0 end where id=p_id; return d; end $$;
-- Abrechnen: beide einig, einer gibt die Niederlage zu, oder der andere schweigt seit 90 Sekunden
create function public.sc_rang_fertig(p_m uuid) returns void language plpgsql security definer set search_path='' as $$
declare m public.sc_match; s boolean; x int; y int; begin select * into m from public.sc_match where id=p_m for update; if m.id is null or m.fertig then return; end if;
 if m.b is null then if m.ea is null then return; end if; x:=public.sc_rang_zahl(m.a,m.ea,m.rb,24); update public.sc_match set fertig=true,da=x where id=p_m; return; end if;
 if m.ea is not null and m.eb is not null then if m.ea=m.eb then if m.ea then update public.sc_match set fertig=true,da=0,db=0 where id=p_m; return; else update public.sc_match set fertig=true,da=0,db=0 where id=p_m; return; end if; end if; s:=m.ea;
 elsif m.ea is false or m.eb is false then s:=coalesce(m.ea,not m.eb);
 elsif (m.ea or m.eb) and m.gemeldet<now()-interval '90 seconds' then s:=coalesce(m.ea,not m.eb); else return; end if;
 x:=public.sc_rang_zahl(m.a,s,m.rb,32); y:=public.sc_rang_zahl(m.b,not s,m.ra,32); update public.sc_match set fertig=true,da=x,db=y where id=p_m; end $$;
-- Offene alte Spiele: ein verlassenes Spiel gegen den Computer zählt als Niederlage
create function public.sc_rang_auf(p_id uuid) returns void language plpgsql security definer set search_path='' as $$
declare m record; begin for m in select * from public.sc_match where not fertig and (a=p_id or b=p_id) loop
  if m.b is null then update public.sc_match set ea=false where id=m.id; perform public.sc_rang_fertig(m.id);
  else perform public.sc_rang_fertig(m.id); update public.sc_match set fertig=true where id=m.id and not fertig and ea is null and eb is null and zeit<now()-interval '3 hours'; end if; end loop; end $$;
create function public.sc_rang_ich(p_id uuid) returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('rp',k.rp,'spiele',k.rspiele,'siege',k.rsiege,'hoch',k.rhoch,'platz',(select count(*)+1 from public.sc_konten o where o.rp>k.rp and o.rspiele>0 and o.zeigen),'suchend',(select count(*) from public.sc_suche q where q.puls>now()-interval '8 seconds' and q.konto<>k.id and q.match is null)) from public.sc_konten k where k.id=p_id $$;
create function public.sc_rang(p_token text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; perform public.sc_rang_auf(i); return public.sc_rang_ich(i); end $$;
create function public.sc_suchen(p_token text,p_neu boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); q public.sc_suche; g public.sc_suche; m uuid; c text; w numeric; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 perform pg_advisory_xact_lock(771204);
 if p_neu then perform public.sc_rang_auf(i); delete from public.sc_suche where konto=i; delete from public.sc_suche where puls<now()-interval '1 minute'; end if;
 insert into public.sc_suche(konto,rp) select i,rp from public.sc_konten where id=i on conflict(konto) do update set puls=now() returning * into q;
 if q.match is null then w:=extract(epoch from now()-q.seit);
  select s.* into g from public.sc_suche s where s.konto<>i and s.match is null and s.puls>now()-interval '6 seconds' and abs(s.rp-q.rp)<=120+12*greatest(w,extract(epoch from now()-s.seit)) order by abs(s.rp-q.rp),s.seit limit 1;
  if g.konto is not null then c:=''; for x in 1..4 loop c:=c||substr('ABCDEFGHJKLMNPQRSTUVWXYZ',1+floor(random()*24)::int,1); end loop;
   insert into public.sc_match(a,b,code,karte,ra,rb) values(g.konto,i,c,floor(random()*1000)::int,g.rp,q.rp) returning id into m; update public.sc_suche set match=m where konto in(i,g.konto); q.match:=m; end if; end if;
 if q.match is null then return jsonb_build_object('wartet',floor(w)); end if;
 return (select jsonb_build_object('match',t.id,'code',t.code,'karte',t.karte,'gast',t.b=i,'geg',k.name,'deko',k.deko,'grp',case when t.b=i then t.ra else t.rb end,'rp',case when t.b=i then t.rb else t.ra end) from public.sc_match t join public.sc_konten k on k.id=case when t.b=i then t.a else t.b end where t.id=q.match); end $$;
create function public.sc_suche_ende(p_token text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); begin if i is not null then perform pg_advisory_xact_lock(771204); delete from public.sc_suche where konto=i and match is null; end if; return jsonb_build_object('ok',true); end $$;
create function public.sc_rang_bot(p_token text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); r int; g int; m uuid; n int; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; perform pg_advisory_xact_lock(771204);
 if exists(select 1 from public.sc_suche where konto=i and match is not null) then return jsonb_build_object('gefunden',true); end if; delete from public.sc_suche where konto=i; perform public.sc_rang_auf(i);
 select rp into r from public.sc_konten where id=i; g:=greatest(300,r+floor(random()*61)::int-30); n:=floor(random()*1000)::int; insert into public.sc_match(a,code,karte,ra,rb) values(i,'',n,r,g) returning id into m; return jsonb_build_object('match',m,'karte',n,'grp',g,'rp',r); end $$;
create function public.sc_rang_ergebnis(p_token text,p_match uuid,p_sieg boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); m public.sc_match; begin if i is null then return jsonb_build_object('fehler','sitzung'); end if; select * into m from public.sc_match where id=p_match and (a=i or b=i) for update; if m.id is null then return jsonb_build_object('fehler','weg'); end if;
 if not m.fertig then if p_sieg and m.zeit>now()-interval '60 seconds' then return jsonb_build_object('fehler','frueh','rang',public.sc_rang_ich(i)); end if;
  update public.sc_match set ea=case when a=i then coalesce(ea,p_sieg) else ea end,eb=case when b=i then coalesce(eb,p_sieg) else eb end,gemeldet=coalesce(gemeldet,now()) where id=p_match; delete from public.sc_suche where konto=i; perform public.sc_rang_fertig(p_match); select * into m from public.sc_match where id=p_match; end if;
 return jsonb_build_object('fertig',m.fertig,'plus',case when m.a=i then m.da else m.db end,'rang',public.sc_rang_ich(i)); end $$;

-- ---- Erweiterte alte Funktionen ----
create or replace function public.sc_profil(p_id uuid) returns jsonb language sql stable security definer set search_path to '' as $$
 select jsonb_build_object('name',k.name,'spiele',k.spiele,'siege',k.siege,'mp_spiele',k.mp_spiele,'mp_siege',k.mp_siege,'kills',k.kills,'lithium',k.lithium,'zeit',k.zeit,
 'sg',jsonb_build_array(coalesce(k.werte->'sg0','0'),coalesce(k.werte->'sg1','0'),coalesce(k.werte->'sg2','0'),coalesce(k.werte->'sg3','0')),
 'zeigen',k.zeigen,'credits',k.credits,'deko',k.deko,'skins',k.skins,'geschenk',k.geschenk is distinct from current_date,'seit',k.erstellt::date,'abz',coalesce(k.werte->'abz','0'),'welle',coalesce(k.werte->'welle','0'),
 'rp',k.rp,'rspiele',k.rspiele,'rsiege',k.rsiege,'clan',(select jsonb_build_object('name',c.name,'kuerzel',c.kuerzel,'wappen',c.wappen) from public.sc_clan_mit m join public.sc_clans c on c.id=m.clan where m.konto=k.id),
 'besitz',coalesce((select jsonb_agg(b.id) from public.sc_besitz b where b.konto=k.id),'[]'::jsonb),
 'staende',coalesce((select jsonb_object_agg(s.art,s.stand) from public.sc_staende s where s.konto=k.id and s.daten is not null),'{}'::jsonb)) from public.sc_konten k where k.id=p_id $$;
create or replace function public.sc_bestenliste(p_art text) returns jsonb language sql stable security definer set search_path to '' as $$
 select coalesce(jsonb_agg(jsonb_build_object('name',name,'wert',wert,'deko',deko) order by wert desc,name),'[]'::jsonb) from (
  select name,deko,case when p_art='siege' then siege when p_art='mp_siege' then mp_siege when p_art='kills' then kills when p_art='rp' then case when rspiele>0 then rp else 0 end when p_art in('welle','abz','sg0','sg1','sg2','sg3') then coalesce((werte->>p_art)::bigint,0) else 0 end as wert
  from public.sc_konten where zeigen order by 3 desc,1 limit 20) t where wert>0 $$;
-- ==ENDE==
create or replace function public.sc_werte(p_token text,p_plus jsonb) returns jsonb language plpgsql security definer set search_path to '' as $$
declare i uuid:=public.sc_wer(p_token); w jsonb; v jsonb; k text; n numeric; a numeric; g int:=0; begin
 if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 select werte into w from public.sc_konten where id=i for update; v:=w;
 if jsonb_typeof(p_plus)='object' then
  foreach k in array array['roll','panzer','gebaeude','schiffe','flieger','sw','fang','elite','lager','huegel','siege','koop','mauer','mine','minek','karten','welle','abz','ausb','kamp'] loop
   if jsonb_typeof(p_plus->k)='number' then
    n:=least(greatest(floor((p_plus->>k)::numeric),0),5000); a:=coalesce((w->>k)::numeric,0);
    w:=jsonb_set(w,array[k],to_jsonb(case when k='ausb' then greatest(a,least(n,1)) when k='kamp' then greatest(a,least(n,27)) when k in('welle','abz') then greatest(a,least(n,999)) else least(a+n,10000000) end));
   end if; end loop;
  update public.sc_konten set werte=w where id=i;
  g:=60*greatest(coalesce((w->>'kamp')::int,0)-coalesce((v->>'kamp')::int,0),0)+100*greatest(coalesce((w->>'ausb')::int,0)-coalesce((v->>'ausb')::int,0),0)
   +25*least(greatest(coalesce((w->>'abz')::int,0)-coalesce((v->>'abz')::int,0),0),20)+15*least(greatest(coalesce((w->>'lager')::int,0)-coalesce((v->>'lager')::int,0),0),20);
  if g>0 then g:=public.sc_gut(i,g); end if; end if;
 return jsonb_build_object('werte',w,'plus',g,'credits',(select credits from public.sc_konten where id=i)); end $$;
create or replace function public.sc_puls(p_token text,p_lage text,p_wo text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i uuid:=public.sc_wer(p_token); begin if i is null then return jsonb_build_object('fehler','sitzung'); end if;
 update public.sc_konten set da=now(),lage=case when p_lage in('on','weg','off') then p_lage else 'on' end,wo=case when p_wo in('Einsatz','Open World','Kampagne','Mehrspieler','Menü') then p_wo else '' end where id=i; perform public.sc_auf_neu(i);
 return jsonb_build_object('auf',(select count(*) from jsonb_array_elements(public.sc_auf_liste(i)) x where (x->>'fertig')::boolean and not (x->>'geholt')::boolean),'clan',(select coalesce(max(h.id),0) from public.sc_clan_chat h join public.sc_clan_mit m on m.clan=h.clan where m.konto=i and h.konto is distinct from i),'bitten',(select count(*) from public.sc_clan_bitte b join public.sc_clan_mit m on m.clan=b.clan where m.konto=i and m.rolle in('chef','vize')),'anfragen',(select coalesce(jsonb_agg(k.name),'[]'::jsonb) from public.sc_freunde f join public.sc_konten k on k.id=f.a where f.b=i and not f.ok),
  'einl',(select coalesce(jsonb_agg(jsonb_build_object('name',k.name,'code',e.code,'z',floor(extract(epoch from e.zeit))) order by e.zeit desc),'[]'::jsonb) from public.sc_einladungen e join public.sc_konten k on k.id=e.von where e.an=i and e.zeit>now()-interval '5 minutes'),
  'on',(select count(*) from public.sc_freunde f join public.sc_konten k on k.id=case when f.a=i then f.b else f.a end where f.ok and i in(f.a,f.b) and public.sc_status(k.da,k.lage)='on')); end $$;
alter table public.sc_auftrag_pool enable row level security; alter table public.sc_auftrag enable row level security; alter table public.sc_clans enable row level security; alter table public.sc_clan_mit enable row level security; alter table public.sc_clan_bitte enable row level security; alter table public.sc_clan_chat enable row level security; alter table public.sc_match enable row level security; alter table public.sc_suche enable row level security;
revoke all on public.sc_auftrag_pool,public.sc_auftrag,public.sc_clans,public.sc_clan_mit,public.sc_clan_bitte,public.sc_clan_chat,public.sc_match,public.sc_suche from anon,authenticated;
revoke execute on function public.sc_clan_folge(),public.sc_zaehler(uuid),public.sc_auf_neu(uuid),public.sc_auf_liste(uuid),public.sc_auftraege(text),public.sc_auftrag_holen(text,text),public.sc_clan_punkte(uuid,int),public.sc_wappen(jsonb),public.sc_clan_von(uuid,uuid),public.sc_clan(text),public.sc_clan_liste(text),public.sc_clan_neu(text,text,text,jsonb,boolean),public.sc_clan_rein(uuid,uuid),public.sc_clan_beitreten(text,uuid),public.sc_clan_antwort(text,text,boolean),public.sc_clan_raus(text),public.sc_clan_rolle(text,text,text),public.sc_clan_aendern(text,jsonb,boolean,text),public.sc_clan_chat(text,bigint),public.sc_clan_sagen(text,text),public.sc_clan_loeschen(text,bigint),public.sc_rang_zahl(uuid,boolean,int,int),public.sc_rang_fertig(uuid),public.sc_rang_auf(uuid),public.sc_rang_ich(uuid),public.sc_rang(text),public.sc_suchen(text,boolean),public.sc_suche_ende(text),public.sc_rang_bot(text),public.sc_rang_ergebnis(text,uuid,boolean),public.sc_gut(uuid,int),public.sc_profil(uuid) from public,anon,authenticated;
grant execute on function public.sc_auftraege(text),public.sc_auftrag_holen(text,text),public.sc_clan(text),public.sc_clan_liste(text),public.sc_clan_neu(text,text,text,jsonb,boolean),public.sc_clan_beitreten(text,uuid),public.sc_clan_antwort(text,text,boolean),public.sc_clan_raus(text),public.sc_clan_rolle(text,text,text),public.sc_clan_aendern(text,jsonb,boolean,text),public.sc_clan_chat(text,bigint),public.sc_clan_sagen(text,text),public.sc_clan_loeschen(text,bigint),public.sc_rang(text),public.sc_suchen(text,boolean),public.sc_suche_ende(text),public.sc_rang_bot(text),public.sc_rang_ergebnis(text,uuid,boolean) to anon;

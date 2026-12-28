# SPDX-License-Identifier: GPL-2.0-or-later
"""One bounded lookup, download or decoder per child. Requests arrive on stdin."""
import contextlib
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone, timedelta
import time
import io
import email.utils
import hashlib
import html
import http.client
import ipaddress
import json
import os
import math
import subprocess
from pathlib import Path
import re
import socket
import ssl
import sys
import tempfile
from urllib.parse import urlencode, urljoin, urlsplit

from defusedxml import ElementTree as XML

DEMO = not os.getenv('LUMEN_PERSONAL')
TEST = os.getenv('LUMEN_LISTEN_FIXTURES', '')
APPLE = TEST or 'https://itunes.apple.com'
RADIO = TEST or 'https://de1.api.radio-browser.info'
MAX_AUDIO = 512 * 1024 * 1024


def check(url):
    if not isinstance(url, str) or len(url) > 3072 or any(ord(c) <= 32 for c in url):
        raise ValueError()
    p = urlsplit(url)
    if p.scheme not in ('http', 'https') or not p.hostname or p.username is not None:
        raise ValueError()
    return p


def connect(address, timeout, *args):
    # Validate the actual addresses used for each connection, including redirects.
    for family, kind, proto, _, addr in socket.getaddrinfo(*address, type=socket.SOCK_STREAM):
        ip = ipaddress.ip_address(addr[0])
        if (not ip.is_global or ip.is_multicast) and not (
                TEST and ip.is_loopback and address[1] == urlsplit(TEST).port):
            continue
        sock = socket.socket(family, kind, proto)
        sock.settimeout(timeout)
        try:
            sock.connect(addr)
            return sock
        except OSError:
            sock.close()
    raise OSError()


def fetch(url, radio=False, *, payload=None, timeout=12):
    if DEMO:
        raise ValueError()
    for _ in range(6):
        p = check(url)
        if p.scheme == 'https':
            conn = http.client.HTTPSConnection(p.hostname, p.port, timeout=timeout,
                                               context=ssl.create_default_context())
        else:
            conn = http.client.HTTPConnection(p.hostname, p.port, timeout=timeout)
        conn._create_connection = connect
        try:
            headers = {'User-Agent': 'LumenStep-Listen/1.0', 'Connection': 'close'}
            if radio:
                headers['Icy-MetaData'] = '1'
            if payload is not None:
                headers['Content-Type'] = 'application/json'
            conn.request('POST' if payload is not None else 'GET', (p.path or '/') + ('?' + p.query if p.query else ''),
                         body=payload, headers=headers)
            response = conn.getresponse()
            if response.status == 200:
                return response
            with response:
                if payload is not None or response.status not in (301, 302, 303, 307, 308):
                    raise OSError()
                url = urljoin(url, response.getheader('Location'))
                if p.scheme == 'https' and check(url).scheme != 'https':
                    raise ValueError()
        finally:
            conn.close()
    raise ValueError()


def read(url, limit=5 * 1024 * 1024, **options):
    with fetch(url, **options) as source:
        data = source.read(limit + 1)
        if len(data) > limit or source.length:
            raise ValueError()
        return data


def clean(text, limit=180):
    return ' '.join(html.unescape(re.sub('<[^<>]*>', ' ', str(text or ''))).split()).replace(' .', '.')[:limit]


def identity(key):
    return hashlib.sha256(key.encode()).hexdigest()


def record(kind, url, title, artist='', key='', **extra):
    check(url)
    return dict(kind=kind, url=url, title=clean(title) or 'Untitled', artist=clean(artist),
                id=identity(kind + ':' + (key or url)), **extra)


# Only pair schedules with the publisher's corresponding live stream. Directory
# name matches can be different affiliates with entirely different schedules.
GUIDE_STATIONS = {
    'wnyc-fm939': ('WNYC 93.9 FM', 'https://fm939.wnyc.org/wnycfm'),
    'wqxr': ('WQXR 105.9 FM', 'https://stream.wqxr.org/wqxr'),
    'q2': ('New Sounds', 'https://stream.wqxr.org/q2'),
}


# Each broadcaster's player publishes the Cadence channel ID alongside
# its audio URL. Keep those pairs together. The UUID also keys the cache.
CADENCE = {
    'a5cdec80-7400-4212-bfa1-ef39c316a95d': ('KBBI 890 AM · Homer, AK',
        'https://kbbi.streamguys1.com/live.mp3'),
    'a8dbfd2d-132b-4671-916d-2493cf6c8d69': ('KDLG 670 AM · Dillingham, AK',
        'https://peace.streamguys1.com:6095/kdlg'),
    'cea8bc5b-42f8-4fef-8e60-d47617aa71fa': ('KOTZ 720 AM · Kotzebue, AK',
        'https://playerservices.streamtheworld.com/api/livestream-redirect/KOTZAM.mp3'),
    'ecf6a965-9711-4983-ba88-8f0bdd58d45b': ('KYUK 640 AM · Bethel, AK',
        'https://playerservices.streamtheworld.com/api/livestream-redirect/KYUKAM.mp3'),
    'db41ecc5-fd58-4dc9-9262-010bf4ee2335': ('KUAZ 1550 AM / 89.1 FM · Tucson, AZ',
        'https://azpm.streamguys1.com/kuaz128.mp3'),
    'b414d536-4b9a-41a1-ba99-906353408f03': ('KJZZ 91.5 FM · Phoenix, AZ',
        'https://kjzz.streamguys1.com/kjzz_aac_64'),
    '1bae3090-930c-4344-a97e-c6afea673445': ('KAZU 90.3 FM · Monterey Bay, CA',
        'https://kazu.streamguys1.com/kazu-npr'),
    'b1e7fe67-faf4-4099-953a-3c11f96b7dcd': ('KUNC 91.5 FM · Greeley, CO',
        'https://ais-sa1.streamon.fm/7890_96k.aac'),
    '0a34f7cb-85d7-4633-9099-5c4ac98a94bd': ('WSHU 1260 AM · Westport, CT',
        'https://wshu-iad.streamguys1.com/wshu-news'),
    'f4363122-21f2-4754-aa6f-2217ea3d4ad5': ('WLRN 91.3 FM · Miami, FL',
        'https://wlrn.streamguys1.com/wlrn-news-web-icy'),
    '5cddac75-ef01-4b3d-815a-2d8fc4c884f6': ('WQCS 88.9 FM · Fort Pierce, FL',
        'https://playerservices.streamtheworld.com/api/livestream-redirect/WQCSFM.mp3'),
    'a01c7747-6472-4cfa-b09b-9f58487be6a3': ('WUSF 89.7 FM · Tampa, FL',
        'https://streaming.wusf.fm/wusf-grove'),
    'd476ae46-99c1-4d72-bc8e-d2b0e193e513': ('WBAA News 920 AM / 101.3 FM · West Lafayette, IN',
        'https://wfyi-live.streamguys1.com/wbaa-news-aac'),
    'b6ccf539-ea5a-44e4-af3c-efe728e7aac4': ('WBAA Classical 105.9 FM · West Lafayette, IN',
        'https://wfyi-live.streamguys1.com/wbaa-classical-aac'),
    'd282879c-e196-433d-823c-bc6a5a9afe29': ('WFYI 90.1 FM · Indianapolis, IN',
        'https://wfyi-iad.streamguys1.com:443/live'),
    '9ba24df4-fff9-4ee9-9d56-0bcf589f68ee': ('WEMU 89.1 FM · Ypsilanti, MI',
        'https://playerservices.streamtheworld.com/api/livestream-redirect/WEMUFMAAC.aac'),
    '913c0cc9-c1c1-4eb6-93bf-ca9489c41ac0': ('WKAR 870 AM · East Lansing, MI',
        'https://wkar.streamguys1.com/wkarnewstalk-web.aac'),
    '048f8b69-8ba4-4e37-b877-43679c885b3a': ('WKAR 90.5 FM · East Lansing, MI',
        'https://wkar.streamguys1.com/wkarfm-web.aac'),
    'a673c700-cb05-4b70-a1f9-5a6260c6b63d': ('KBIA 91.3 FM · Columbia, MO',
        'https://das-sa43.cdnstream1.com/6062'),
    '2edfb643-4010-4f9e-a6f8-78b08d5dbc2d': ('KCUR 89.3 FM · Kansas City, MO',
        'https://kcur.streamguys1.com/kcur-website-icy'),
    '2448b6ae-f5f5-4243-a7a3-cfd16a8d507a': ('WFAE 90.7 FM · Charlotte, NC',
        'https://wfae-ice.streamguys1.com/wfae1'),
    '2b05b6ee-036c-4249-ad97-a17145b59856': ('WUNC 91.5 FM · Chapel Hill, NC',
        'https://wunc-ice.streamguys1.com/wunc-128.mp3'),
    'c431bbfa-87b1-447e-b82d-0bf20e92ca15': ('WAMC 1400 AM / 90.3 FM · Albany, NY',
        'https://playerservices.streamtheworld.com/api/livestream-redirect/WAMCFMAAC.aac'),
    'c91a608b-2239-4643-a534-bbd3e2c869f7': ('WXXI 1370 AM / 105.9 FM · Rochester, NY',
        'https://playerservices.streamtheworld.com/api/livestream-redirect/WXXIAM.mp3'),
    '21d11052-bac7-4a34-b12e-fadb0de503d3': ('WOSU 89.7 FM · Columbus, OH',
        'https://wosu.streamguys1.com/NPR_128.aac'),
    'af9cfef1-5665-436c-bec6-8c51aae723fa': ('WOSA 101.1 FM · Columbus, OH',
        'https://wosu.streamguys1.com/Classical_128.aac'),
    '3966d679-06ff-4e7c-8fdd-c3931c6fa30f': ('WVXU 91.7 FM · Cincinnati, OH',
        'https://stream.cinradio.org/wvxu'),
    'cc6b5da0-46fb-4618-b4f0-8cd71e1a5c88': ('WGUC 90.9 FM · Cincinnati, OH',
        'https://stream.cinradio.org/wguc'),
    'bd780327-9f6a-43c8-81c8-9fa5b79deaf5': ('WESA 90.5 FM · Pittsburgh, PA',
        'https://ais-sa3.cdnstream1.com/2556_128.aac'),
    'fe7d043a-a210-42ea-92c6-4c351639504e': ('KUT 90.5 FM · Austin, TX',
        'https://streams.kut.org/4426_128.mp3?aw_0_1st.playerid=kut-web'),
    'b90e054f-2565-42b1-aff5-c744bc8fc70d': ('KUTX 98.9 FM · Austin, TX',
        'https://streams.kut.org/4428_192.mp3?aw_0_1st.playerid=kutx-web'),
    '774fb150-db37-4d1e-b11e-977706d1ca80': ('KUER 90.1 FM · Salt Lake City, UT',
        'https://kuer.streamguys1.com/high_icy'),
    '3f553ded-3260-4f81-a6ed-c602a21b1f23': ('WHRV 89.5 FM · Norfolk, VA',
        'https://stationwhrv.whro.org/128.mp3'),
    '1929734a-b12b-4add-bf5a-e6334c525ac5': ('KUOW 94.9 FM · Seattle, WA',
        'https://playerservices.streamtheworld.com/api/livestream-redirect/KUOWFM_HIGH_MP3.mp3'),
}


def listings(station, events, now):
    for event in events[:500]:
        try:
            info = event['attributes']
            start, end = (datetime.fromisoformat(info[k]) for k in ('start', 'end'))
            if not start.tzinfo or not end.tzinfo or end <= start or end.timestamp() <= now:
                continue
            title = clean(info.get('parentTitle') or info.get('scheduleEventTitle'))
            if not title:
                continue
            episode = clean(info.get('scheduleEventTitle'))
            description = clean(info.get('longDescription'), 800)
            yield record('program', station['url'], title, station['title'] +
                         (' · ' + episode if episode and episode != title else ''),
                         key=f"{station['id']}:{start.timestamp()}:{title}",
                         station=station['id'], series=identity(title.casefold()),
                         start=start.timestamp(), end=end.timestamp(), notes=description)
        except (KeyError, ValueError, TypeError, OverflowError):
            continue


def schedule_data(slug):
    if slug not in CADENCE:
        return read((TEST or 'https://wnyc.org') + '/api/schedule/' + slug, 1024 * 1024, timeout=4)
    today = datetime.now(timezone.utc).date()
    # Include yesterday so broadcasts crossing midnight remain discoverable.
    query = {'channelId': slug, 'startDate': str(today - timedelta(days=1)),
             'endDate': str(today + timedelta(days=3)), 'from': 0, 'size': 250,
             'includeProgramDetails': True}
    return read((TEST or 'https://cadence.nprstations.org') + '/api/cadence/widget/',
                1024 * 1024, payload=json.dumps(query).encode(), timeout=4)


def cadence_events(data):
    events = []
    for row in data['episodes'][:250]:
        try:
            show = row['episode']
            events.append(dict(attributes=dict(parentTitle=show['programName'],
                start=show['start']['utc'], end=show['end']['utc'],
                scheduleEventTitle=show.get('episodeName'), longDescription=show.get('description'))))
        except (KeyError, TypeError):
            continue
    return events


def station_guide(slug, directory, refresh, now):
    name, url = (CADENCE if slug in CADENCE else GUIDE_STATIONS)[slug]
    station = record('station', TEST + '/audio' if TEST else url, name,
                     'US public radio' if slug in CADENCE else 'New York Public Radio', key=slug)
    path = Path(directory) / ('schedule-' + slug + '.json') if directory else None

    def parse(data):
        events = json.loads(data)
        if slug in CADENCE:
            events = cadence_events(events)
        if not isinstance(events, list):
            raise ValueError()
        rows = list(listings(station, events, now))
        if not rows:
            raise ValueError()
        return rows

    cached = None
    if path:
        with contextlib.suppress(OSError, ValueError, TypeError, KeyError):
            with path.open('rb') as cache:
                cached = parse(cache.read(1024 * 1024))
                if not refresh and 0 <= now - os.fstat(cache.fileno()).st_mtime < 900:
                    return station, cached, False
    try:
        data = schedule_data(slug)
        rows = parse(data)
    except (OSError, ValueError, TypeError, KeyError, http.client.HTTPException):
        return station, cached, True
    if path:
        with contextlib.suppress(OSError):
            with tempfile.NamedTemporaryFile(dir=directory, delete=False) as temp:
                temp.write(data)
            os.replace(temp.name, path)
    return station, rows, False


def demo_guide(now):
    for index, station in enumerate(s for s in samples() if s['kind'] == 'station'):
        events = []
        for offset in range(6):
            start = now - 1200 + offset * 3600
            title, topic = [('Field Notes', 'Forest ecology'), ('In Orbit', 'Space science'),
                            ('Sound Maps', 'Music and travel')][(index + offset) % 3]
            events.append(dict(attributes=dict(parentTitle=title, scheduleEventTitle=topic,
                start=datetime.fromtimestamp(start, timezone.utc).isoformat(),
                end=datetime.fromtimestamp(start + 3600, timezone.utc).isoformat())))
        yield station, list(listings(station, events, now)), False


def guide(directory=None, refresh=False):
    now = time.time()
    programs, stations = {}, []
    cached, missing = False, 0
    if DEMO:
        results = demo_guide(now)
    else:
        with ThreadPoolExecutor(max_workers=4) as pool:
            results = pool.map(lambda slug: station_guide(slug, directory, refresh, now),
                               [*GUIDE_STATIONS, *CADENCE])
    for station, rows, stale in results:
        if not rows:
            missing += 1
            continue
        cached |= stale
        stations.append(station)
        programs.update((row['id'], row) for row in rows)
    if not programs:
        raise ValueError()
    return dict(stations=stations, cached=cached, programs=sorted(programs.values(), key=lambda p: p['start']),
                missing=missing)


def stations(args):
    query = '/json/stations/search?' + urlencode(args)
    try:
        return json.loads(read(RADIO + query))
    except (OSError, ValueError, http.client.HTTPException):
        if TEST:
            raise
        return json.loads(read('https://de2.api.radio-browser.info' + query))


def directory(kind, term):
    term = term.strip()
    if term.startswith(('https://', 'http://')):
        if kind == 'shows':
            return feed(term)
        return [record('station', term, check(term).hostname, 'Internet radio')]
    if any(symbol in term for symbol in ('://', '?', '/', '@')) or len(term) > 150:
        raise ValueError()
    result = {}
    band = None
    if kind == 'shows':
        args = dict(media='podcast', entity='podcast', term=term or 'science', limit=35)
        rows = json.loads(read(APPLE + '/search?' + urlencode(args)))['results']
    else:
        field, _, value = term.partition(':')
        if field not in ('tag', 'country', 'language', 'state', 'countrycode'):
            field, value = 'name', term
        args = dict(hidebroken='true', order='clickcount', reverse='true', limit=60)
        if value.strip():
            args[field] = value.strip()
        # The directory has no band field. Match explicit AM/FM tokens or
        # frequencies only, skip corrupted ??? names, and never match callsigns
        # like JOZZ5AM-FM where digits are glued to letters.
        upper = term.upper()
        if upper == 'AM':
            band = re.compile(r'(?<![A-Za-z0-9])(?:\d{3,4}\s*AM|AM(?:\s*\d{3,4})?)(?![A-Za-z0-9])', re.I)
            args.update(name='AM', limit=400)
        elif upper == 'FM':
            band = re.compile(r'(?<![A-Za-z0-9])(?:\d{2,3}(?:\.\d)?\s*FM|FM(?:\s*\d{2,3}(?:\.\d)?)?)(?![A-Za-z0-9])', re.I)
            args.update(name='FM', limit=400)
        if band and not TEST:
            verified = list(CADENCE.items()) if upper == 'AM' else [*GUIDE_STATIONS.items(), *CADENCE.items()]
            for slug, (vname, vurl) in verified:
                if band.search(vname):
                    st = record('station', vurl, vname,
                                'New York Public Radio' if slug in GUIDE_STATIONS else 'US public radio', key=slug)
                    result[st['id']] = st
                if len(result) >= 12:
                    break
        rows = stations(args)
        # Someone who types “jazz” or “Vermont” means the music or the place.
        for other in () if rows or band or field != 'name' or not value.strip() else ('tag', 'state'):
            del args[field]
            field = other
            args[field] = value.strip()
            rows = stations(args)
            if rows:
                break
    for row in rows:
        try:
            if kind == 'shows':
                item = record('show', row['feedUrl'], row['collectionName'], row.get('artistName'))
            else:
                rname = row.get('name') or ''
                if row.get('hls') or '???' in rname:
                    continue
                if band and (not band.search(rname) or (term.upper() == 'AM' and rname.upper().startswith('FM '))):
                    continue
                desc = ' · '.join(filter(None, [row.get('state'), row.get('country'), row.get('codec'), row.get('tags')]))
                item = record('station', row.get('url_resolved') or row['url'], rname, desc,
                              key=row.get('stationuuid', ''))
            result[item['id']] = item
            if len(result) >= 60:
                break
        except (KeyError, TypeError, ValueError):
            continue
    return list(result.values())


def seconds(text):
    try:
        n = 0
        # A clock of many parts would be added up for hours.
        for part in text.split(':', 3):
            n = 60 * n + int(part)
        return max(0, min(n, 604800))
    except (ValueError, AttributeError):
        return 0


def feed(url):
    channel = XML.fromstring(read(url)).find('channel')
    show = record('show', url, channel.findtext('title'), channel.findtext('{*}author'))
    result = {}
    for item in channel.findall('item'):
        enc = next((e for e in item.findall('enclosure') if e.get('url') and
                    not e.get('type', '').startswith(('video/', 'image/'))), None)
        if enc is None:
            continue
        media = urljoin(url, enc.get('url'))
        try:
            date = int(email.utils.parsedate_to_datetime(item.findtext('pubDate')).timestamp())
        except (TypeError, ValueError, OverflowError):
            date = 0
        links = {}
        for name in ('chapters', 'transcript'):
            for e in item.findall('{*}' + name):
                if e.get('url') and len(e.get('url')) <= 2048:
                    links[name] = urljoin(url, e.get('url'))
                    break
        try:
            episode = record('episode', media, item.findtext('title'), show['title'],
                             key=show['id'] + (item.findtext('guid') or media), show=show['id'],
                             duration=seconds(item.findtext('{*}duration')), date=date,
                             notes=clean(item.findtext('description'), 2400), **links)
            result[episode['id']] = episode
        except ValueError:
            continue
    if not result:
        raise ValueError()
    return [show] + sorted(result.values(), key=lambda r: -r['date'])[:100]


def opml(path):
    with open(path, 'rb') as source:
        data = source.read(2097153)
    if len(data) > 2097152:
        raise ValueError()
    result = {}
    for node in XML.fromstring(data).iter('outline'):
        try:
            url = node.get('xmlUrl')
            item = record('show', url, node.get('title') or node.get('text') or check(url).hostname)
            result[item['id']] = item
        except ValueError:
            pass
    if not result or len(result) > 500:
        raise ValueError()
    return list(result.values())


def samples():
    shows, stations, episodes = [], [], []
    for n, (title, host, episode, station, genre) in enumerate([
            ('Field Notes', 'Mira Chen', 'The quietest hour in the forest', 'Daybreak FM', 'Jazz'),
            ('In Orbit', 'Noah Reed', 'A telescope beyond the moon', 'Night Signal', 'Ambient'),
            ('Sound Maps', 'Avery Bell', 'Under the city streets', 'The Listening Room', 'Classical')]):
        show = record('show', f'https://sample.invalid/{n}', title, host, sample=n)
        shows.append(show)
        stations.append(record('station', show['url'], station, genre + ' · Sample station', sample=n))
        episodes.append(record('episode', show['url'], episode, title, show=show['id'],
                               sample=n, date=3-n, duration=12 if n==1 else 14, notes='Offline audio sample · ' + host))
    # An offline preview book uses the same generated PCM as the sample shows.
    books = []
    if DEMO and os.environ.get('LUMEN_MUSIC_LIBRARY'):
        sample = next(Path(os.environ['LUMEN_MUSIC_LIBRARY']).glob('*/*.wav'), None)
        if sample:
            try:
                preview = book(sample)
                step = preview['duration'] / 3
                preview.update(title='The Lightkeeper', artist='Ada Marsh', narrator='Leo Brooks',
                               id=identity('sample:book'), sample=0,
                               chapters=[dict(id=f'chapter-{i}', title=title, start=i*step, end=(i+1)*step)
                                         for i, title in enumerate(('The harbor', 'The crossing', 'Homeward'))])
                books.append(preview)
            except (OSError, ValueError, KeyError, IndexError, subprocess.SubprocessError):
                pass
    return shows + stations + episodes + books


class RadioStream:
    """Remove ICY blocks before decoding. Only the title reaches the UI."""
    def __init__(self, response):
        self.response = response
        self.remaining = self.interval = int(response.getheader('icy-metaint'))
        if self.interval < 1:
            raise ValueError()

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.response.close()

    def read(self, size):
        if not self.remaining:
            length = self.response.read(1)
            if not length:
                return b''
            metadata = self.response.read(length[0] * 16)
            match = re.search(b"StreamTitle='(.*?)';", metadata)
            if match:
                title = clean(match[1].decode('utf8', 'replace'))
                print('Title ' + title, file=sys.stderr, flush=True)
            self.remaining = self.interval
        chunk = self.response.read(min(size, self.remaining))
        self.remaining -= len(chunk)
        return chunk


def radio_source(url):
    response = fetch(url, True)
    # Resolve one static playlist ourselves. Never delegate URL handling or
    # access to local files to the decoder, including for nested playlists.
    mime = response.getheader('Content-Type', '').partition(';')[0].lower()
    if mime in ('audio/x-mpegurl', 'audio/mpegurl', 'audio/x-scpls') or check(url).path.lower().endswith(('.m3u', '.pls')):
        with response:
            data = response.read(65537)
            if len(data) > 65536 or b'#EXT-X-' in data:
                raise ValueError()
        for line in data.decode('utf-8-sig').splitlines():
            address = re.sub(r'^File[0-9]+= *', '', line.strip(), flags=re.I)
            if address.startswith(('http://', 'https://')):
                if check(url).scheme == 'https' and check(address).scheme != 'https':
                    continue
                response = fetch(address, True)
                break
        else:
            raise ValueError()
    if response.getheader('icy-metaint'):
        return RadioStream(response)
    return response


def source_for(item, path):
    if path.is_file():
        return path.open('rb')
    if DEMO and 'sample' in item:
        files = sorted(Path(os.environ['LUMEN_MUSIC_LIBRARY']).glob('*/*.wav'))
        return files[item['sample'] % len(files)].open('rb')
    return radio_source(item['url']) if item['kind'] == 'station' else fetch(item['url'])


def audio(source):
    import av
    av.logging.set_level(av.logging.PANIC)
    return av.open(source, options={'protocol_whitelist': 'pipe',
                                   'format_whitelist': 'mp3,aac,flac,ogg,wav,mov,mp4,m4a,3gp,3g2,mj2',
                                   'analyzeduration': '1000000', 'probesize': '131072'})


def download(item, path):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    # Unlinked temporary file until validated. Interrupted transfers leave no visible download.
    with source_for(item, path) as source, tempfile.TemporaryFile(dir=path.parent) as temp:
        while data := source.read(65536):
            if temp.tell() + len(data) > MAX_AUDIO:
                raise ValueError()
            temp.write(data)
        if getattr(source, 'length', 0):
            raise ValueError()
        temp.seek(0)
        with audio(temp) as container:
            next(container.decode(audio=0))
        temp.seek(0)
        import shutil
        fd, name = tempfile.mkstemp(dir=path.parent, suffix='.part')
        partial = Path(name)
        try:
            with os.fdopen(fd, 'wb') as output:
                shutil.copyfileobj(temp, output)
            os.replace(partial, path)
        finally:
            partial.unlink(missing_ok=True)


BOOK_TAGS = 'artist,album_artist,album,title,composer,narrator'
BOOK_TYPES = {'.mp3', '.m4b', '.m4a', '.flac', '.ogg', '.opus', '.wav'}


def revision(path):
    stat = path.stat()
    return f'{stat.st_size}-{stat.st_mtime_ns}'


def book(root):
    """Index one explicit file or one book folder without modifying the originals."""
    root = Path(root).resolve(strict=True)
    folder = root.is_dir()
    files = [root]
    if folder:
        def natural(path):
            return [int(x) if x.isdigit() else x.casefold()
                    for x in re.split('(\\d+)', str(path.relative_to(root)))]
        files = []
        for file in root.rglob('*'):
            if file.suffix.lower() in BOOK_TYPES and not file.is_symlink() and file.is_file():
                files.append(file)
                if len(files) > 1000:
                    raise ValueError()
        files.sort(key=natural)
    if not 1 <= len(files) <= 1000:
        raise ValueError()
    parts, chapters = [], []
    offset = 0.
    for index, file in enumerate(files):
        if file.suffix.lower() not in BOOK_TYPES or not file.is_file():
            raise ValueError()
        stamp = revision(file)
        # PyAV 14 on Debian does not expose embedded chapter tables.
        raw = subprocess.check_output([
            '/usr/bin/ffprobe', '-v', 'error', '-threads', '2', '-protocol_whitelist', 'file',
            '-format_whitelist', 'mov,mp4,m4a,3gp,3g2,mj2,mp3,flac,ogg,wav',
            '-select_streams', 'a:0', '-show_entries',
            f'stream=duration:stream_tags={BOOK_TAGS}:format=duration:format_tags={BOOK_TAGS}:'
            'chapter=start_time:chapter_tags=title',
            '-of', 'json', str(file)], timeout=15, stderr=subprocess.DEVNULL)
        data = json.loads(raw)
        stream = data['streams'][0]
        length = float(stream.get('duration') or data['format']['duration'])
        if not math.isfinite(length) or length <= 0 or length + offset > 864000 or stamp != revision(file):
            raise ValueError()
        # Ogg stores Vorbis comments on the audio stream.
        tags = {k.lower(): clean(v) for section in (stream, data['format'])
                for k, v in section.get('tags', {}).items() if v}
        if index == 0:
            author = tags.get('album_artist') or tags.get('artist') or 'Unknown author'
            narrator = tags.get('narrator') or tags.get('composer') or ''
            title = tags.get('album') if folder else tags.get('title') or tags.get('album')
        parts.append(dict(file=str(file), start=offset, duration=length, revision=stamp))
        cuts = {}
        for chapter in data.get('chapters', []):
            start = float(chapter['start_time'])
            if 0 <= start < length:
                cuts[start] = clean(chapter.get('tags', {}).get('title'))
        if not cuts or min(cuts) > .05:
            cuts[0.] = tags.get('title') or file.stem
        for i, start in enumerate(sorted(cuts)):
            chapters.append(dict(start=offset + (start if i else 0.),
                                 title=cuts[start] or f'Chapter {len(chapters) + 1}',
                                 id=f'chapter-{len(chapters)}'))
        offset += length
    for i, chapter in enumerate(chapters):
        chapter['end'] = chapters[i+1]['start'] if i+1 < len(chapters) else offset
    return dict(kind='book', id=identity('book:' + str(root)), url='', root=str(root),
                artist=author, title=title or (root.name if folder else root.stem),
                narrator=narrator, duration=offset, parts=parts, chapters=chapters)


class LibraryServer:
    """One user-selected HTTPS origin. Never follow redirects or media URLs."""
    def __init__(self, account):
        if DEMO:
            raise ValueError()
        self.account = account.copy()
        self.kind = account['service']
        self.base = check(account['address'].rstrip('/'))
        self.fixture = (TEST and self.base.hostname == '127.0.0.1'
                        and self.base.port == urlsplit(TEST).port and self.base.scheme == 'http')
        if (self.base.scheme != 'https' and not self.fixture) or self.base.query or self.base.fragment:
            raise ValueError()
        if self.kind not in ('Navidrome', 'Jellyfin', 'Audiobookshelf'):
            raise ValueError()
        if self.kind == 'Jellyfin' and 'token' not in account:
            response = self.json('/Users/AuthenticateByName',
                                 body=dict(Username=account['user'], Pw=self.account.pop('secret')))
            self.account.update(token=response['AccessToken'], uid=response['User']['Id'])
        self.key = identity(json.dumps([self.kind, self.base.geturl(), account.get('user', '')]))

    def open(self, path, params=None, body=None, offset=None):
        headers = {'User-Agent': 'LumenStep Listen/1'}
        params = dict(params or {})
        account = self.account
        if self.kind == 'Navidrome':
            salt = os.urandom(16).hex()
            token = hashlib.md5((account['secret'] + salt).encode()).hexdigest()
            params.update(u=account['user'], t=token, s=salt, v='1.16.1', c='Listen', f='json')
        elif self.kind == 'Jellyfin':
            headers['Authorization'] = ('MediaBrowser Client="Listen", Device="LumenStep", '
                                        f'DeviceId="{account["device"]}", Version="1"')
            if 'token' in account:
                headers['Authorization'] += f', Token="{account["token"]}"'
        else:
            headers['Authorization'] = 'Bearer ' + account['secret']
        if offset is not None:
            headers['Range'] = f'bytes={offset}-'
        if body is not None:
            headers['Content-Type'] = 'application/json'
            body = json.dumps(body).encode()
        connection = http.client.HTTPConnection if self.fixture else http.client.HTTPSConnection
        with contextlib.closing(connection(self.base.hostname, self.base.port, timeout=12)) as client:
            uri = self.base.path + path + ('?' + urlencode(params) if params else '')
            headers['Connection'] = 'close'
            client.request('POST' if body else 'GET', uri, body, headers)
            response = client.getresponse()
            if response.status not in (200, 206):
                response.close()
                raise ValueError()
            return response

    def json(self, path, params=None, body=None):
        with self.open(path, params, body) as response:
            raw = response.read(8388609)
            if len(raw) > 8388608:
                raise ValueError()
            return json.loads(raw)

    def row(self, kind, key, title, artist='', duration=0, **extra):
        key = identifier(key)
        if not math.isfinite(duration) or not 0 <= duration <= 864000:
            raise ValueError()
        return dict(kind=kind, url='', server=self.key, remote=key, service=self.kind,
                    id=identity(self.key + ':' + kind + ':' + key), title=clean(title) or 'Untitled',
                    artist=clean(artist), duration=duration, **extra)

    def browse(self, term, item, page):
        limit = 100
        offset = page * limit
        if self.kind == 'Navidrome':
            reply = self.json('/rest/search3.view', dict(query=term, songCount=limit,
                              songOffset=offset, artistCount=0, albumCount=0))['subsonic-response']
            if reply['status'] != 'ok':
                raise ValueError()
            return [self.row('song', r['id'], r['title'], r.get('artist'), r.get('duration', 0),
                             album=clean(r.get('album'))) for r in (reply.get('searchResult3') or {}).get('song', [])]
        if self.kind == 'Jellyfin':
            rows = self.json('/Items', dict(UserId=self.account['uid'], Recursive='true',
                             IncludeItemTypes='Audio', Limit=limit, StartIndex=offset,
                             SortBy='SortName', SearchTerm=term))['Items']
            return [self.row('song', r['Id'], r['Name'], ', '.join(r.get('Artists') or []),
                             r.get('RunTimeTicks', 0)/1e7, album=clean(r.get('Album'))) for r in rows]
        if not item:
            return [self.row('shelf', r['id'], r['name'], 'Audiobook library')
                    for r in self.json('/api/libraries')['libraries'] if r.get('mediaType') == 'book']
        key = identifier(item['remote'])
        if item['kind'] == 'volume':
            return [self.expand(key)]
        if term:
            result = self.json(f'/api/libraries/{key}/search', dict(q=term, limit=limit))
            rows = [r['libraryItem'] for r in result.get('book', [])]
        else:
            rows = self.json(f'/api/libraries/{key}/items', dict(limit=limit, page=page,
                             sort='media.metadata.title'))['results']
        return [self.volume(r) for r in rows]

    def volume(self, item):
        meta = item['media']['metadata']
        author = meta.get('authorName') or ', '.join(a['name'] for a in meta.get('authors', []))
        return self.row('volume', item['id'], meta['title'], author)

    def expand(self, key):
        item = self.json(f'/api/items/{key}', dict(expanded=1))
        book = self.volume(item)
        media = item['media']
        total = 0.
        parts = []
        # Expanded audio tracks can carry only a playback URL. Use the
        # indexed file list for inodes and ignore server-supplied URLs.
        files = media.get('audioFiles') or media['tracks']
        for track in sorted(files, key=lambda entry: entry.get('index', 0)):
            if track.get('exclude') or track.get('isExcluded'):
                continue
            duration = float(track['duration'])
            if duration <= 0 or not math.isfinite(duration) or total + duration > 864000:
                raise ValueError()
            parts.append(dict(ino=identifier(str(track['ino'])), start=total, duration=duration))
            total += duration
        if not parts or len(parts) > 2000:
            raise ValueError()
        cuts = {float(c['start']): clean(c.get('title')) for c in media.get('chapters', [])
                if 0 <= float(c['start']) < total}
        if not cuts:
            cuts = {p['start']: '' for p in parts}
        cuts.setdefault(0., '')
        times = sorted(cuts) + [total]
        chapters = [dict(start=t, end=times[i+1], title=cuts[t] or f'Chapter {i+1}', id=f'chapter-{i}')
                    for i, t in enumerate(times[:-1])]
        meta = media['metadata']
        narrator = meta.get('narratorName') or ', '.join(meta.get('narrators') or [])
        return self.row('book', key, book['title'], book['artist'], total, parts=parts,
                        chapters=chapters, narrator=clean(narrator))

    def stream(self, item, part=None):
        if self.key != item['server']:
            raise ValueError()
        key = identifier(item['remote'])
        if self.kind == 'Navidrome':
            return RangeStream(self, '/rest/stream.view', dict(id=key, format='raw'))
        if self.kind == 'Jellyfin':
            return RangeStream(self, f'/Audio/{key}/stream', dict(static='true'))
        return RangeStream(self, f'/api/items/{key}/file/{identifier(part["ino"])}/download', {})


def identifier(value):
    if not re.fullmatch(r'[a-zA-Z0-9_-]{1,256}', value):
        raise ValueError()
    return value


class RangeStream(io.RawIOBase):
    """Keep one HTTP response open for sequential reads. Reopen only on a seek."""
    def __init__(self, server, path, params):
        self.server, self.path, self.params = server, path, params
        self.offset = 0
        self.response = None
        self.size = None
        self.reopen()

    def reopen(self):
        response = self.server.open(self.path, self.params, offset=self.offset)
        self.response = response
        if response.status == 206:
            span = re.fullmatch(r'bytes (\d+)-(\d+)/(\d+)', response.getheader('Content-Range', ''))
            if not span or int(span[1]) != self.offset or int(span[2])+1 != int(span[3]):
                raise ValueError()
            self.size = int(span[3])
        elif self.offset:
            raise ValueError()

    def readable(self):
        return True

    def seekable(self):
        return self.size is not None

    def tell(self):
        return self.offset

    def read(self, size=-1):
        if self.offset == self.size:
            return b''
        if self.response is None:
            self.reopen()
        chunk = self.response.read(size)
        if not chunk and self.size is not None and self.offset < self.size:
            raise OSError()
        self.offset += len(chunk)
        return chunk

    def seek(self, offset, whence=0):
        if not self.seekable():
            raise OSError()
        target = (0, self.offset, self.size)[whence] + offset
        if not 0 <= target <= self.size:
            raise OSError()
        if target != self.offset and self.response:
            self.response.close()
            self.response = None
        self.offset = target
        return target

    def close(self):
        if self.response:
            self.response.close()
        super().close()


def decode(item, path, start, speed, account=None):
    server = LibraryServer(account) if 'server' in item else None
    if item['kind'] == 'book':
        for part in item['parts']:
            local = max(0., start - part['start'])
            if round(local * 48000) >= round(part['duration'] * 48000):
                continue
            if server:
                stream = server.stream(item, part)
            else:
                file = Path(part['file'])
                if not file.is_file() or revision(file) != part['revision']:
                    raise ValueError()
                stream = file.open('rb')
            with stream as source:
                # Honor the indexed part boundaries across encoder padding
                # and tempo filter latency, even for books with many files.
                frames = round((part['duration'] - local) * 48000 / speed)
                decode_source(source, local, speed, frames)
    else:
        with (server.stream(item) if server else source_for(item, path)) as source:
            decode_source(source, start, speed)
    # Only a clean end has a trailing byte after the complete stereo frames.
    sys.stdout.buffer.write(b'!')


def decode_source(source, start, speed, remaining=None):
    import av
    with audio(source) as container:
        stream = container.streams.audio[0]
        stream.thread_count = 2
        converter = av.AudioResampler(format='flt', layout='stereo', rate=48000)
        skip = int(start * 48000)
        # Seek near the requested time, then trim from the first actual PTS.
        # Long books must not decode hours of discarded audio to resume.
        seeking = start > 2 and (remaining is not None or isinstance(source, RangeStream)) and source.seekable()
        origin = stream.start_time or 0
        if seeking:
            container.seek(origin + int((start - 1) / stream.time_base), stream=stream)
        graph = None
        if speed != 1:
            graph = av.filter.Graph()
            entry = graph.add_abuffer(sample_rate=48000, format='flt', layout='stereo',
                                      time_base='1/48000')
            tempo = graph.add('atempo', str(speed))
            sink = graph.add('abuffersink')
            entry.link_to(tempo)
            tempo.link_to(sink)
            graph.configure()

        def write(frame):
            nonlocal remaining
            size = frame.samples
            if remaining is not None:
                size = min(size, remaining)
                remaining -= size
            sys.stdout.buffer.write(bytes(frame.planes[0])[:size * 8])

        def send(frame):
            if graph is None:
                if frame:
                    write(frame)
                return
            graph.push(frame)
            while True:
                try:
                    out = graph.pull()
                except (BlockingIOError, EOFError):
                    return
                write(out)

        played = False
        for packet in container.demux(stream):
            for raw in packet.decode():
                if seeking:
                    if raw.pts is None:
                        raise ValueError()
                    skip = max(0, round((start - float((raw.pts-origin)*stream.time_base)) * 48000))
                    seeking = False
                for frame in converter.resample(raw):
                    if skip >= frame.samples:
                        skip -= frame.samples
                        continue
                    if skip:
                        segment = av.AudioFrame(format='flt', layout='stereo', samples=frame.samples-skip)
                        segment.sample_rate = 48000
                        segment.planes[0].update(bytes(frame.planes[0])[skip*8:frame.samples*8])
                        frame, skip = segment, 0
                    frame.pts = None
                    send(frame)
                    played = True
        for frame in converter.resample(None):
            send(frame)
        send(None)
        if not played or getattr(source, 'length', 0):
            raise ValueError()
        if remaining:
            if remaining > 24000:
                raise ValueError()
            sys.stdout.buffer.write(bytes(remaining * 8))


def run(request):
    action = request['action']
    if action == 'server':
        server = LibraryServer(request['account'])
        rows = server.browse(request['term'], request['item'], request['page'])
        return dict(account=server.account, server=server.key, records=rows, page=request['page'])
    if action == 'book':
        return [book(request['term'])]
    if action == 'guide':
        return guide(request['directory'], request.get('term') == 'refresh')
    if action == 'samples':
        return samples()
    if action in ('shows', 'radio'):
        return directory(action, request['term'])
    if action == 'opml':
        return opml(request['term'])
    if action == 'feed':
        return feed(request['term'])
    if action == 'details':
        item = request['item']
        text = item.get('notes', '')
        if 'chapters' in item:
            for chapter in json.loads(read(item['chapters'], 512000))['chapters'][:100]:
                t = int(chapter['startTime'])
                text += f"\n{t//60}:{t%60:02d}  " + clean(chapter.get('title'))
        if 'transcript' in item:
            text += '\n\n' + clean(read(item['transcript'], 1048576).decode('utf8'), 100000)
        return text
    item = request['item']
    if not re.fullmatch('[0-9a-f]{64}', item['id']):
        raise ValueError()
    path = Path(request['directory']) / 'Downloads' / item['id']
    if action == 'download':
        if not path.is_file():
            download(item, path)
        return []
    if action == 'decode':
        decode(item, path, request['start'], request['speed'], request.get('account'))
        return None
    raise ValueError()


if __name__ == '__main__':
    os.umask(0o077)
    try:
        result = run(json.load(sys.stdin))
        if result is not None:
            print(json.dumps({'result': result}))
    except Exception:
        # Signed enclosure and feed URLs must never be included in errors or logs.
        sys.exit(1)

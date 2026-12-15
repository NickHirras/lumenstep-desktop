# SPDX-License-Identifier: GPL-2.0-or-later
"""Evolution clients for sources belonging to a specific GOA account."""
import hashlib
import time
from datetime import datetime, timezone
from email import policy
from email.message import EmailMessage
from email.parser import BytesParser

import gi
for namespace, version in (("Goa", "1.0"), ("EDataServer", "1.2"), ("EBook", "1.2"),
                           ("EBookContacts", "1.2"), ("ECal", "2.0"), ("ICalGLib", "3.0"),
                           ("Camel", "1.2")):
    gi.require_version(namespace, version)
from gi.repository import Goa, EDataServer as E, EBook, EBookContacts as B, ECal, ICalGLib as I, Camel

from launch import row
from model import Conflict, times, validate


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def sources(registry, account_id, extension):
    # A local or another user's default source is never a fallback.
    for source in registry.list_enabled(extension):
        parent = registry.find_extension(source, E.SOURCE_EXTENSION_GOA)
        if parent and parent.get_extension(E.SOURCE_EXTENSION_GOA).get_account_id() == account_id:
            yield source


def contact_record(card):
    p = card.props
    name = p.full_name or p.email_1 or p.mobile_phone or "(Unnamed)"
    values = [v or "" for v in [p.given_name, p.family_name, p.email_1, p.mobile_phone]]
    result = row(name, p.email_1 or p.mobile_phone or "", name, p.email_1, p.email_2,
                 p.email_3, p.email_4, p.mobile_phone, p.home_phone, p.business_phone)
    # EDS can reorder UID and TEL parameters between list and get.
    revision = next((line for line in card.to_string(B.VCardFormat(1)).splitlines()
                     if line.startswith("REV:")), "")
    return dict(result, id=p.id, version=digest(repr((revision, values, result))), values=values)


def date_text(t):
    if t.is_date():
        return f"{t.get_year():04}-{t.get_month():02}-{t.get_day():02}"
    return datetime.fromtimestamp(t.as_timet(), timezone.utc).astimezone().isoformat()


def ical_date(spec):
    if "date" in spec:
        return I.Time.new_from_string(spec["date"].replace("-", ""))
    instant = datetime.fromisoformat(spec["dateTime"])
    return I.Time.new_from_timet_with_zone(int(instant.timestamp()), False, I.Timezone.get_utc_timezone())


def event_record(component):
    title, address = component.get_summary() or "", component.get_location() or ""
    start, end = map(date_text, (component.get_dtstart(), component.get_dtend()))
    when = start + " to " + end + (" (end exclusive)" if len(start) == 10 else "")
    result = row(title or "(Busy)", when, title, when, address, component.get_description())
    restricted = any(component.count_properties(getattr(I.PropertyKind, key + "_PROPERTY"))
                     for key in ("RRULE", "RDATE", "RECURRENCEID", "ATTENDEE", "ORGANIZER"))
    return dict(result, id=component.get_uid(), version=digest(component.as_ical_string()),
                values=[title, start, end, address], restricted=restricted)


class AddressBook:
    def __init__(self, source):
        self.client = EBook.BookClient.connect_sync(source, 3, None)

    def pull(self):
        _, cards = self.client.get_contacts_sync('(contains "x-evolution-any-field" "")', None)
        return sorted((contact_record(card) for card in cards), key=lambda r: r["title"].casefold())

    def push(self, action, values, old):
        flags = B.BookOperationFlags.CONFLICT_FAIL
        if old:
            _, card = self.client.get_contact_sync(old["id"], None)
            if contact_record(card)["version"] != old["version"]:
                raise Conflict()
            if action == "delete":
                return self.client.remove_contact_sync(card, flags, None)
        else:
            card = B.Contact.new()
        p = card.props
        if not old or old["values"][:2] != values[:2]:
            p.given_name, p.family_name = values[:2]
            p.full_name = " ".join(values[:2]).strip() or values[2] or values[3]
            p.file_as = p.full_name
        if not old or values[2] != old["values"][2]:
            p.email_1 = values[2] or None
        if not old or values[3] != old["values"][3]:
            p.mobile_phone = values[3] or None
        if old:
            return self.client.modify_contact_sync(card, flags, None)
        return self.client.add_contact_sync(card, flags, None)


class Calendar:
    def __init__(self, source):
        self.client = ECal.Client.connect_sync(source, ECal.ClientSourceType.EVENTS, 3, None)

    def pull(self):
        now, rows = int(time.time()), []
        def collect(component, start, end, *unused):
            record = event_record(component)
            if self.client.is_readonly():
                record["restricted"] = True
            rows.append(record)
            return True
        self.client.generate_instances_sync(now, now + 30 * 86400, None, collect, None)
        return sorted(rows, key=lambda r: r["values"][1])

    def push(self, action, values, old):
        flags = ECal.OperationFlags.CONFLICT_FAIL | ECal.OperationFlags.DISABLE_ITIP_MESSAGE
        if self.client.is_readonly():
            raise Conflict()
        if old:
            _, component = self.client.get_object_sync(old["id"], None, None)
            current = event_record(component)
            if current["restricted"] or current["version"] != old["version"]:
                raise Conflict()
            if action == "delete":
                return self.client.remove_object_sync(old["id"], None, ECal.ObjModType.ALL, flags, None)
        else:
            component = I.Component.new_vevent()
        component.set_summary(values[0])
        component.set_location(values[3])
        if not old or values[1:3] != old["values"][1:3]:
            start, end = map(ical_date, times(values))
            component.set_dtstart(start)
            component.set_dtend(end)
        if old:
            return self.client.modify_object_sync(component, ECal.ObjModType.ALL, flags, None)
        return self.client.create_object_sync(component, flags, None)


class MailSession(Camel.Session):
    def do_get_oauth2_access_token_sync(self, service, cancellable):
        token, expiry = self.oauth.call_get_access_token_sync(cancellable)
        return True, token, expiry

    def do_authenticate_sync(self, service, mechanism, cancellable):
        return service.authenticate_sync("XOAUTH2", cancellable) == Camel.AuthenticationResult.ACCEPTED


def compose(sender, values):
    letter = EmailMessage(policy=policy.SMTP)
    letter["From"], letter["To"], letter["Subject"] = sender, values[0], values[1]
    letter.set_content(values[2])
    mime = Camel.MimeMessage.new()
    mime.construct_from_stream_sync(Camel.StreamMem.new_with_buffer(letter.as_bytes()), None)
    return mime


def mail_record(mime, mailbox, uid, flags):
    stream = Camel.StreamMem.new()
    mime.write_to_stream_sync(stream, None)
    raw = bytes(stream.get_byte_array())
    msg = BytesParser(policy=policy.default).parsebytes(raw)
    body = msg.get_body(preferencelist=("plain",))
    text = body.get_content(errors="replace") if body else "[No plain text body]"
    unread = not bool(flags & Camel.MessageFlags.SEEN)
    star = bool(flags & Camel.MessageFlags.FLAGGED)
    address = str(msg.get("To" if mailbox == "sent" else "From", ""))
    subject = str(msg.get("Subject", "(No subject)"))
    prefix = ("[Sent] " if mailbox == "sent" else "") + ("★ " if star else "") + ("● " if unread else "")
    result = row(prefix + subject, address, subject, address, str(msg.get("Date", "")), "\n" + text)
    return dict(result, id=mailbox + ":" + uid, version=hashlib.sha256(raw).hexdigest(),
                unread=unread, star=star)


def sent_folder(info):
    while info:
        if (info.flags & Camel.FOLDER_TYPE_MASK) == Camel.FolderInfoFlags.TYPE_SENT:
            return info.full_name
        child = sent_folder(info.child)
        if child:
            return child
        info = info.next


class Mail:
    def __init__(self, obj, cache):
        self.email = obj.get_mail().props.email_address
        cache.mkdir(mode=0o700, parents=True, exist_ok=True)
        Camel.init(str(cache), True)
        Camel.provider_init()
        self.session = MailSession(user_data_dir=str(cache), user_cache_dir=str(cache / "cache"))
        self.session.oauth = obj.get_oauth2_based()
        self.store = self.service("imapx", "imap.gmail.com", 993, Camel.ProviderType.STORE)
        self.smtp = self.service("smtp", "smtp.gmail.com", 465, Camel.ProviderType.TRANSPORT)

    def service(self, protocol, host, port, kind):
        svc = self.session.add_service(protocol, protocol, kind)
        p = svc.ref_settings().props
        p.host, p.port, p.user = host, port, self.email
        p.security_method = Camel.NetworkSecurityMethod.SSL_ON_ALTERNATE_PORT
        p.auth_mechanism = "XOAUTH2"
        if protocol == "imapx":
            p.use_idle = False
        return svc

    def folders(self):
        self.store.connect_sync(None)
        result = {"inbox": self.store.get_inbox_folder_sync(None)}
        flags = Camel.StoreGetFolderInfoFlags.RECURSIVE
        name = sent_folder(self.store.get_folder_info_sync(None, flags, None))
        if name:
            result["sent"] = self.store.get_folder_sync(name, Camel.StoreGetFolderFlags.NONE, None)
        return result

    def pull(self):
        rows = []
        for mailbox, folder in self.folders().items():
            folder.refresh_info_sync(None)
            for uid in sorted(folder.get_uids(), key=int, reverse=True)[:(25 if mailbox == "inbox" else 10)]:
                info = folder.get_message_info(uid)
                if info and info.get_size() <= 12 * 1024 * 1024:
                    rows.append(mail_record(folder.get_message_sync(uid, None), mailbox, uid,
                                            folder.get_message_flags(uid)))
        return rows

    def push(self, action, values, old):
        if action == "send":
            msg = compose(self.email, values)
            self.smtp.connect_sync(None)
            return self.smtp.send_to_sync(msg, msg.get_from(), msg.get_recipients(Camel.RECIPIENT_TYPE_TO), None)
        mailbox, uid = old["id"].split(":", 1)
        folder = self.folders()[mailbox]
        folder.refresh_info_sync(None)
        current = mail_record(folder.get_message_sync(uid, None), mailbox, uid, folder.get_message_flags(uid))
        if current["version"] != old["version"]:
            raise Conflict()
        mask = Camel.MessageFlags.SEEN if action in ("read", "unread") else Camel.MessageFlags.FLAGGED
        folder.set_message_flags(uid, int(mask), int(mask) if action in ("read", "star") else 0)
        return folder.synchronize_sync(False, None)

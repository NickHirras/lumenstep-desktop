// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

@class LMCalDate, LMCalAlarm, LMCalRecurrenceRule, LMCalEvent, LMLocalStore;

@interface LMCalDate : NSObject <NSCoding, NSCopying> {
@public
    NSCalendarDate *_date;
    BOOL _isDate;
}
+ (instancetype)dateWithCalendarDate:(NSCalendarDate *)date withTime:(BOOL)time;
+ (instancetype)dateWithICalString:(NSString *)str isDate:(BOOL)isDate;
- (NSCalendarDate *)calendarDate;
- (BOOL)isDate;
- (NSString *)icalTime;
- (NSComparisonResult)compare:(id)other;
@end

@interface LMCalRecurrenceRule : NSObject <NSCoding, NSCopying> {
@public
    int _frequency;
    int _repeatCount;
    int _repeatInterval;
    LMCalDate *_until;
    NSArray *_byDay;
}
- (id)initWithFrequency:(int)freq count:(int)count;
- (id)initWithFrequency:(int)freq until:(LMCalDate *)until;
- (id)initWithFrequency:(int)freq;
+ (instancetype)ruleWithICalString:(NSString *)rrule;
- (int)frequency;
- (int)repeatCount;
- (int)count;
- (void)setRepeatCount:(int)count;
- (int)repeatInterval;
- (int)interval;
- (void)setRepeatInterval:(int)interval;
- (LMCalDate *)until;
- (void)setUntil:(LMCalDate *)until;
- (NSArray *)byDay;
- (void)setByDay:(NSArray *)days;
- (NSString *)icalString;
- (BOOL)occursOnDay:(NSCalendarDate *)day fromStart:(NSCalendarDate *)startDate durationMinutes:(int)durationMinutes allDay:(BOOL)allDay;
@end

@interface LMCalAlarm : NSObject <NSCoding, NSCopying> {
@public
    BOOL _isAbsolute;
    double _relativeTrigger;
    LMCalDate *_absoluteTrigger;
    NSString *_action;
    NSString *_summary;
    id _element;
}
+ (id)alarm;
- (BOOL)isAbsoluteTrigger;
- (double)relativeTrigger;
- (void)setRelativeTrigger:(double)seconds;
- (id)absoluteTrigger;
- (void)setAbsoluteTrigger:(LMCalDate *)date;
- (id)element;
- (void)setElement:(id)element;
- (NSString *)action;
- (void)setAction:(NSString *)action;
- (NSString *)summary;
- (void)setSummary:(NSString *)summary;
@end

@interface LMCalEvent : NSObject <NSCoding, NSCopying> {
@public
    NSString *uid;
    NSString *title;
    NSString *location;
    id text;
    LMCalDate *sdate;
    int duration;
    BOOL allDay;
    LMCalRecurrenceRule *rrule;
    NSMutableArray *alarms;
    id store;
    // What occursOnDay: has worked out, for runs of 64 days in one time zone. A redraw asks
    // every event about each of 42 days.
    struct { NSInteger run; uint64_t known, yes; } seen[4];
    NSTimeZone *seenZone;
    NSInteger firstDay;
}
- (id)initWithStartDate:(LMCalDate *)date duration:(int)minutes title:(NSString *)aTitle;
- (NSString *)UID;
- (void)setUID:(NSString *)value;
- (NSString *)summary;
- (void)setSummary:(NSString *)aTitle;
- (LMCalDate *)startDate;
- (void)setStartDate:(LMCalDate *)date;
- (int)duration;
- (void)setDuration:(int)minutes;
- (BOOL)allDay;
- (void)setAllDay:(BOOL)isAllDay;
- (NSString *)location;
- (void)setLocation:(NSString *)loc;
- (id)text;
- (void)setText:(id)aText;
- (LMCalRecurrenceRule *)rrule;
- (void)setRRule:(LMCalRecurrenceRule *)rule;
- (id)store;
- (void)setStore:(id)aStore;
- (BOOL)hasAlarms;
- (NSArray *)alarms;
- (void)setAlarms:(NSArray *)newAlarms;
- (void)addAlarm:(LMCalAlarm *)alarm;
- (void)removeAlarm:(LMCalAlarm *)alarm;
- (BOOL)occursOnDay:(NSCalendarDate *)day;
@end

@interface LMLocalStore : NSObject {
@public
    NSString *_name;
    NSString *_path;
    NSMutableArray *_events;
    NSMutableDictionary *_byUID;
    BOOL _modified;
    BOOL _writable;
    BOOL _unreadable;
    BOOL _displayed;
}
- (id)initWithName:(NSString *)name path:(NSString *)path;
- (NSString *)name;
- (NSString *)path;
- (BOOL)writable;
// The file is there and is not a calendar that can be read. It is set aside before the next write.
- (BOOL)unreadable;
- (void)setWritable:(BOOL)writable;
- (BOOL)displayed;
- (void)setDisplayed:(BOOL)value;
- (BOOL)modified;
- (void)add:(LMCalEvent *)event;
- (void)remove:(LMCalEvent *)event;
- (void)update:(LMCalEvent *)event;
- (LMCalEvent *)elementWithUID:(NSString *)aUID;
- (NSArray *)allEvents;
- (void)loadFromDisk;
- (BOOL)write;
@end

@interface LMStoreManager : NSObject {
@public
    NSMutableDictionary *_stores;
    NSMutableArray *_order;
    NSString *_defaultStoreName;
}
+ (id)globalManager;
- (void)configureStores:(NSArray *)names defaultStore:(NSString *)defaultName personal:(BOOL)personal;
- (id)storeForName:(NSString *)name;
- (void)addStoreNamed:(NSString *)name;
- (id)storeEnumerator;
- (NSArray *)allEvents;
- (id)defaultStore;
- (void)synchronise;
- (NSSet *)visibleAppointmentsForDay:(LMCalDate *)date;
@end

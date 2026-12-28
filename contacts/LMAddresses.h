// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, ADPropertyType) {
    ADErrorInProperty = 0,
    ADStringProperty = 1,
    ADIntegerProperty = 2,
    ADRealProperty = 3,
    ADDateProperty = 4,
    ADArrayProperty = 5,
    ADDictionaryProperty = 6,
    ADDataProperty = 7,
    ADMultiValueMask = 0x100,
    ADMultiStringProperty = ADMultiValueMask | ADStringProperty,
    ADMultiIntegerProperty = ADMultiValueMask | ADIntegerProperty,
    ADMultiRealProperty = ADMultiValueMask | ADRealProperty,
    ADMultiDateProperty = ADMultiValueMask | ADDateProperty,
    ADMultiArrayProperty = ADMultiValueMask | ADArrayProperty,
    ADMultiDictionaryProperty = ADMultiValueMask | ADDictionaryProperty,
    ADMultiDataProperty = ADMultiValueMask | ADDataProperty,
};

extern NSString *const ADDatabaseChangedNotification;

extern NSString *const ADUIDProperty;
extern NSString *const ADCreationDateProperty;
extern NSString *const ADModificationDateProperty;

extern NSString *const ADFirstNameProperty;
extern NSString *const ADLastNameProperty;
extern NSString *const ADMiddleNameProperty;
extern NSString *const ADOrganizationProperty;
extern NSString *const ADJobTitleProperty;
extern NSString *const ADEmailProperty;
extern NSString *const ADPhoneProperty;
extern NSString *const ADAddressProperty;
extern NSString *const ADNoteProperty;
extern NSString *const ADImageProperty;
extern NSString *const ADImageTypeProperty;

extern NSString *const ADGroupNameProperty;

extern NSString *const ADAddressStreetKey;
extern NSString *const ADAddressCityKey;
extern NSString *const ADAddressStateKey;
extern NSString *const ADAddressZIPKey;
extern NSString *const ADAddressCountryKey;

extern NSString *const ADEmailWorkLabel;
extern NSString *const ADEmailHomeLabel;
extern NSString *const ADPhoneWorkLabel;
extern NSString *const ADPhoneHomeLabel;
extern NSString *const ADPhoneMobileLabel;
extern NSString *const ADAddressWorkLabel;
extern NSString *const ADAddressHomeLabel;

@class ADAddressBook;

@interface ADMultiValue : NSObject <NSCopying, NSMutableCopying> {
@protected
    ADPropertyType type;
    NSMutableArray *entries;
    NSString *primaryId;
}
- (id)initWithType:(ADPropertyType)aType;
- (ADPropertyType)propertyType;
- (NSUInteger)count;
- (id)valueAtIndex:(NSUInteger)index;
- (NSString *)labelAtIndex:(NSUInteger)index;
- (NSString *)identifierAtIndex:(NSUInteger)index;
- (NSUInteger)indexForIdentifier:(NSString *)identifier;
- (NSString *)primaryIdentifier;
@end

@interface ADMutableMultiValue : ADMultiValue
- (NSString *)addValue:(id)value withLabel:(NSString *)label;
- (NSString *)addValue:(id)value withLabel:(NSString *)label identifier:(NSString *)identifier;
- (BOOL)insertValue:(id)value withLabel:(NSString *)label atIndex:(NSUInteger)index;
- (BOOL)removeValueAndLabelAtIndex:(NSUInteger)index;
- (BOOL)replaceValueAtIndex:(NSUInteger)index withValue:(id)value;
- (BOOL)replaceLabelAtIndex:(NSUInteger)index withLabel:(NSString *)label;
- (BOOL)setPrimaryIdentifier:(NSString *)identifier;
@end

@interface ADRecord : NSObject {
@protected
    NSMutableDictionary *values;
    BOOL readOnlyFlag;
    ADAddressBook *ownerBook;
}
+ (NSArray *)properties;
+ (ADPropertyType)typeOfProperty:(NSString *)property;
- (NSString *)uniqueId;
- (BOOL)readOnly;
- (id)valueForProperty:(NSString *)property;
- (BOOL)setValue:(id)value forProperty:(NSString *)property;
- (BOOL)removeValueForProperty:(NSString *)property;
- (NSDictionary *)contentDictionary;
@end

@interface ADPerson : ADRecord
- (NSData *)imageData;
- (BOOL)setImageData:(NSData *)data;
- (NSString *)imageDataFile;
@end

@interface ADGroup : ADRecord {
@protected
    NSMutableArray *memberUIDs;
}
- (NSArray *)members;
- (BOOL)addMember:(ADPerson *)person;
- (BOOL)removeMember:(ADPerson *)person;
- (NSArray *)subgroups;
@end

@interface ADAddressBook : NSObject {
@protected
    NSMutableArray *peopleList;
    NSMutableArray *groupsList;
    NSMutableDictionary *recordsByUID;
    NSString *storagePath;
    BOOL dirty;
    BOOL unreadable;
}
+ (ADAddressBook *)sharedAddressBook;
- (NSArray *)people;
- (NSArray *)groups;
- (ADRecord *)recordForUniqueId:(NSString *)uniqueId;
- (BOOL)addRecord:(ADRecord *)record;
- (BOOL)removeRecord:(ADRecord *)record;
- (NSArray *)membersForGroup:(ADGroup *)group;
- (BOOL)addMember:(ADPerson *)person forGroup:(ADGroup *)group;
- (BOOL)removeMember:(ADPerson *)person forGroup:(ADGroup *)group;
- (BOOL)hasUnsavedChanges;
- (BOOL)unreadable;
- (BOOL)save;
- (void)revert;
@end

@interface ADVCFConverter : NSObject {
@protected
    BOOL outputMode;
    NSMutableString *outputBuffer;
    NSArray *lines;
    NSUInteger cursor;
}
- (id)initForInput;
- (id)initForOutput;
- (BOOL)useString:(NSString *)string;
- (ADRecord *)nextRecord;
- (BOOL)storeRecord:(ADRecord *)record;
- (NSString *)string;
@end

/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "Pilot.h"

#include "Config.h"
#include "core/DeviceModel.h"
#include "core/OsproberEntry.h"
#include "core/PartUtils.h"
#include "core/PartitionActions.h"
#include "core/PartitionCoreModule.h"
#include "core/PartitionInfo.h"

#include "GlobalStorage.h"
#include "JobQueue.h"
#include "locale/Global.h"
#include "ViewManager.h"
#include "modulesystem/ModuleManager.h"
#include "partition/FileSystem.h"
#include "partition/PartitionIterator.h"
#include "partition/PartitionQuery.h"
#include "utils/Logger.h"
#include "utils/Units.h"
#include "utils/Variant.h"
#include "viewpages/ExecutionViewStep.h"

#include <kpmcore/core/device.h>
#include <kpmcore/core/partition.h>
#include <kpmcore/core/partitiontable.h>
#include <kpmcore/fs/filesystem.h>

#include <QAbstractItemModel>
#include <QCoreApplication>
#include <QFile>
#include <QFileInfo>
#include <QFutureWatcher>
#include <QJsonArray>
#include <QJsonDocument>
#include <QRegularExpression>
#include <QWidget>
#include <QtConcurrent/QtConcurrent>

#include <fcntl.h>
#include <unistd.h>

using Calamares::Partition::PartitionIterator;

// The other system keeps this much more than it uses today, as Calamares' own
// page requires before it lets a volume shrink.
static const double KEEP_HEADROOM = 1.1;
// What Debian's signed startup programs need on a startup volume that another
// system already uses, several times over.
static const qint64 STARTUP_ROOM = 32 * 1024 * 1024;

static QString
sysfs( const QString& path )
{
    QFile file( path );
    if ( !file.open( QIODevice::ReadOnly ) )
    {
        return QString();
    }
    return QString::fromLocal8Bit( file.readAll() ).simplified();
}

static bool
canHibernate()
{
    // The kernel leaves "disk" out of this list when it will not hibernate, for
    // example while Secure Boot has it locked down.
    return sysfs( QStringLiteral( "/sys/power/state" ) ).split( ' ' ).contains( QStringLiteral( "disk" ) );
}

static bool
hasSwap( Device* device )
{
    for ( auto it = PartitionIterator::begin( device ); it != PartitionIterator::end( device ); ++it )
    {
        if ( ( *it )->fileSystem().type() == FileSystem::LinuxSwap )
        {
            return true;
        }
    }
    return false;
}

static QObject*
settingsOf( QObject* step )
{
    // The stock steps keep what the person chose in a child named Config.
    const auto children = step->findChildren< QObject* >( QString(), Qt::FindDirectChildrenOnly );
    for ( QObject* child : children )
    {
        if ( qstrcmp( child->metaObject()->className(), "Config" ) == 0 )
        {
            return child;
        }
    }
    return nullptr;
}

static bool
selectByKey( QObject* settings, const char* property, const QString& key )
{
    auto* model = qobject_cast< QAbstractItemModel* >( settings->property( property ).value< QObject* >() );
    if ( !model )
    {
        return false;
    }
    const int role = model->roleNames().key( "key", -1 );
    for ( int row = 0; role >= 0 && row < model->rowCount(); ++row )
    {
        if ( model->index( row, 0 ).data( role ).toString() == key )
        {
            model->setProperty( "currentIndex", row );
            return true;
        }
    }
    return false;
}


PilotViewStep::PilotViewStep( QObject* parent )
    : Calamares::ViewStep( parent )
    , m_config( new Config( this ) )
    , m_core( new PartitionCoreModule( this ) )
    , m_widget( new QWidget() )
    , m_channel( new QFile( this ) )
{
    // Reports go to descriptor 3 when the engine helper started Calamares,
    // which keeps them apart from Calamares' own log on the standard streams.
    if ( !( fcntl( 3, F_GETFD ) != -1 && m_channel->open( 3, QIODevice::WriteOnly | QIODevice::Unbuffered ) ) )
    {
        m_channel->open( 1, QIODevice::WriteOnly | QIODevice::Unbuffered );
    }

    QFile input;
    if ( input.open( 0, QIODevice::ReadOnly ) )
    {
        m_request = QJsonDocument::fromJson( input.readAll() ).object();
    }

    auto* queue = Calamares::JobQueue::instance();
    connect( queue,
             &Calamares::JobQueue::progress,
             this,
             [ this ]( qreal fraction, const QString& step )
             { report( { { "event", "progress" }, { "fraction", fraction }, { "step", step } } ); } );
    connect( queue,
             &Calamares::JobQueue::failed,
             this,
             [ this ]( const QString& message, const QString& details )
             { stop( QStringLiteral( "install-failed" ), message, details ); } );
    connect( queue,
             &Calamares::JobQueue::finished,
             this,
             [ this ]
             {
                 if ( !m_finished )
                 {
                     m_finished = true;
                     report( { { "event", "done" } } );
                     QCoreApplication::exit( 0 );
                 }
             } );

    auto* modules = Calamares::ModuleManager::instance();
    connect( modules,
             &Calamares::ModuleManager::requirementsComplete,
             this,
             [ this ]( bool )
             {
                 m_loaded = true;
                 proceed();
             } );
    connect( modules,
             &Calamares::ModuleManager::modulesFailed,
             this,
             [ this ]( const QStringList& names )
             { stop( QStringLiteral( "engine" ), QStringLiteral( "Modules did not load" ), names.join( ' ' ) ); } );
}

PilotViewStep::~PilotViewStep()
{
    if ( m_widget && m_widget->parent() == nullptr )
    {
        m_widget->deleteLater();
    }
}

QString
PilotViewStep::prettyName() const
{
    return QStringLiteral( "LumenStep" );
}

QWidget*
PilotViewStep::widget()
{
    return m_widget;
}

bool
PilotViewStep::isNextEnabled() const
{
    return m_ready;
}

bool
PilotViewStep::isBackEnabled() const
{
    return false;
}

bool
PilotViewStep::isAtBeginning() const
{
    return true;
}

bool
PilotViewStep::isAtEnd() const
{
    return true;
}

Calamares::JobList
PilotViewStep::jobs() const
{
    return m_core->jobs( m_config );
}

void
PilotViewStep::setConfigurationMap( const QVariantMap& configurationMap )
{
    // The same preparation as Calamares' PartitionViewStep.
    m_config->setConfigurationMap( configurationMap );
    m_config->fillGSSecondaryConfiguration();

    auto* gs = Calamares::JobQueue::instance()->globalStorage();
    if ( configurationMap.contains( "swapPartitionName" ) )
    {
        gs->insert( "swapPartitionName", Calamares::getString( configurationMap, "swapPartitionName" ) );
    }
    gs->insert( "defaultPartitionTableType", Calamares::getString( configurationMap, "defaultPartitionTableType" ) );
    m_requiredBytes = Calamares::GiBtoBytes( gs->value( "requiredStorageGiB" ).toDouble() );

    m_core->partitionLayout().init( m_config->defaultFsType(), configurationMap.value( "partitionLayout" ).toList() );
    m_besideLayout = configurationMap.value( "besidePartitionLayout" ).toList();
    m_core->dirFSRestrictLayout().init( configurationMap.value( "directoryFilesystemRestrictions" ).toList() );

    auto* watcher = new QFutureWatcher< void >( this );
    connect( watcher,
             &QFutureWatcher< void >::finished,
             this,
             [ this, watcher ]
             {
                 watcher->deleteLater();
                 m_scanned = true;
                 proceed();
             } );
    watcher->setFuture( QtConcurrent::run( [ this ] { m_core->init(); } ) );
}

void
PilotViewStep::proceed()
{
    if ( !m_scanned || !m_loaded || m_started )
    {
        return;
    }
    m_started = true;

    const QString action = m_request.value( "action" ).toString();
    if ( action == QLatin1String( "probe" ) )
    {
        probe();
    }
    else if ( action == QLatin1String( "install" ) )
    {
        install();
    }
    else
    {
        stop( QStringLiteral( "bad-request" ), QStringLiteral( "No action was requested" ) );
    }
}

void
PilotViewStep::probe()
{
    QJsonArray drives;
    auto* devices = m_core->deviceModel();
    for ( int row = 0; row < devices->rowCount(); ++row )
    {
        drives.append( describe( devices->deviceForIndex( devices->index( row ) ) ) );
    }
    m_finished = true;
    report( { { "event", "probe" },
              { "uefi", PartUtils::isEfiSystem() },
              { "hibernation", canHibernate() },
              { "requiredBytes", m_requiredBytes },
              { "drives", drives } } );
    QCoreApplication::exit( 0 );
}

QJsonObject
PilotViewStep::describe( Device* device ) const
{
    const QString name = QFileInfo( device->deviceNode() ).fileName();
    const QString block = QStringLiteral( "/sys/block/" ) + name;
    const QString where = QFileInfo( block ).canonicalFilePath();

    QString connection = QStringLiteral( "internal" );
    if ( where.contains( QLatin1String( "/usb" ) ) )
    {
        connection = QStringLiteral( "usb" );
    }
    else if ( name.startsWith( QLatin1String( "mmcblk" ) ) )
    {
        connection = QStringLiteral( "card" );
    }

    QJsonArray volumes;
    QJsonArray systems;
    qint64 unused = 0;
    if ( device->partitionTable() )
    {
        const auto found = m_core->osproberEntries();
        for ( auto it = PartitionIterator::begin( device ); it != PartitionIterator::end( device ); ++it )
        {
            const Partition* partition = *it;
            if ( Calamares::Partition::isPartitionFreeSpace( partition ) )
            {
                unused = qMax( unused, partition->capacity() );
                continue;
            }
            QJsonObject volume = describe( device, partition );
            for ( const auto& entry : found )
            {
                if ( entry.path == partition->partitionPath() )
                {
                    volume.insert( "system", entry.prettyName );
                    systems.append( entry.prettyName );
                }
            }
            volumes.append( volume );
        }
    }

    return { { "path", device->deviceNode() },
             { "model", device->name().simplified() },
             { "vendor", sysfs( block + "/device/vendor" ) },
             { "serial", sysfs( block + "/device/serial" ) },
             { "size", device->capacity() },
             { "connection", connection },
             { "removable", sysfs( block + "/removable" ) == QLatin1String( "1" ) },
             { "spinning", sysfs( block + "/queue/rotational" ) == QLatin1String( "1" ) },
             { "layout", device->partitionTable() ? device->partitionTable()->typeName() : QStringLiteral( "none" ) },
             { "unused", unused },
             { "systems", systems },
             { "volumes", volumes } };
}

QJsonObject
PilotViewStep::describe( Device*, const Partition* partition ) const
{
    Logger::Once once;
    const FileSystem& fs = partition->fileSystem();
    const bool shrinks = PartUtils::canBeResized( const_cast< Partition* >( partition ), once );
    const qint64 used = partition->used();
    QJsonObject volume { { "path", partition->partitionPath() },
                         { "kind", Calamares::Partition::untranslatedFS( fs.type() ) },
                         { "label", fs.label().isEmpty() ? partition->label() : fs.label() },
                         { "size", partition->capacity() },
                         { "used", used },
                         { "startup", PartUtils::isEfiBootable( partition ) },
                         { "locked",
                           fs.type() == FileSystem::BitLocker || fs.type() == FileSystem::Luks
                               || fs.type() == FileSystem::Luks2 },
                         { "mounted", partition->isMounted() },
                         { "shrinks", shrinks } };
    if ( shrinks && used >= 0 )
    {
        // The limits Calamares' own page puts on the divider between the two systems.
        volume.insert( "keepAtLeast", qRound64( double( used ) * KEEP_HEADROOM ) );
        volume.insert( "keepAtMost", partition->capacity() - m_requiredBytes - Calamares::GiBtoBytes( 2.1 ) );
    }
    return volume;
}

void
PilotViewStep::install()
{
    const QString problem = chooseDrive();
    if ( !problem.isEmpty() )
    {
        // chooseDrive() has reported it.
        return;
    }
    if ( !applyRegion() )
    {
        stop( QStringLiteral( "bad-request" ), QStringLiteral( "Unknown language or time zone" ) );
        return;
    }
    m_ready = true;
    advance();
}

bool
PilotViewStep::applyRegion()
{
    // What Calamares' locale step would store for its localecfg job. That
    // step keeps its settings private, so it is not in the sequence; the time
    // zone itself is set by the finishing script.
    static const QRegularExpression name( QStringLiteral( "^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+){1,2}$" ) );
    static const QRegularExpression code( QStringLiteral( "^[a-z]{2,3}_[A-Z]{2}\\.UTF-8$" ) );
    const QString zone = m_request.value( "timezone" ).toString();
    const QString language = m_request.value( "language" ).toString();
    if ( !name.match( zone ).hasMatch() || !QFileInfo( QStringLiteral( "/usr/share/zoneinfo/" ) + zone ).isFile()
         || !code.match( language ).hasMatch() )
    {
        return false;
    }

    QVariantMap locale;
    for ( const char* key : { "LANG",
                              "LC_NUMERIC",
                              "LC_TIME",
                              "LC_MONETARY",
                              "LC_PAPER",
                              "LC_NAME",
                              "LC_ADDRESS",
                              "LC_TELEPHONE",
                              "LC_MEASUREMENT",
                              "LC_IDENTIFICATION" } )
    {
        locale.insert( QString::fromLatin1( key ), language );
    }
    auto* gs = Calamares::JobQueue::instance()->globalStorage();
    Calamares::Locale::insertGS( *gs, locale, Calamares::Locale::InsertMode::Overwrite );
    gs->insert( "locationRegion", zone.section( '/', 0, 0 ) );
    gs->insert( "locationZone", zone.section( '/', 1 ) );
    return true;
}

QString
PilotViewStep::chooseDrive()
{
    const QJsonObject wanted = m_request.value( "drive" ).toObject();
    Device* device = nullptr;
    auto* devices = m_core->deviceModel();
    for ( int row = 0; row < devices->rowCount(); ++row )
    {
        Device* candidate = devices->deviceForIndex( devices->index( row ) );
        if ( candidate->deviceNode() == wanted.value( "path" ).toString() )
        {
            device = candidate;
        }
    }
    // The drive must still be the one the person confirmed by name and size.
    if ( !device || device->capacity() != qint64( wanted.value( "size" ).toDouble() )
         || device->name().simplified() != wanted.value( "model" ).toString() )
    {
        stop( QStringLiteral( "drive-changed" ), QStringLiteral( "The chosen drive is no longer the same" ) );
        return QStringLiteral( "drive-changed" );
    }

    const QString mode = m_request.value( "mode" ).toString();
    if ( mode == QLatin1String( "erase" ) )
    {
        return applyErase( device );
    }
    if ( mode == QLatin1String( "beside" ) )
    {
        return applyBeside( device );
    }
    stop( QStringLiteral( "bad-request" ), QStringLiteral( "Unknown install mode" ), mode );
    return QStringLiteral( "bad-request" );
}

QString
PilotViewStep::applyErase( Device* device )
{
    if ( device->capacity() < m_requiredBytes )
    {
        stop( QStringLiteral( "drive-too-small" ), QStringLiteral( "The drive is too small" ) );
        return QStringLiteral( "drive-too-small" );
    }

    m_config->setInstallChoice( Config::InstallChoice::Erase );
    // Calamares makes no swap at all when what is left beside it would be less
    // than the room asked for. Each call starts the drive's layout over.
    const auto layOut = [ & ]( Config::SwapChoice swap, qint64 room )
    {
        m_config->setSwapChoice( swap );
        auto* gs = Calamares::JobQueue::instance()->globalStorage();
        PartitionActions::Choices::AutoPartitionOptions options { gs->value( "defaultPartitionTableType" ).toString(),
                                                                  m_config->eraseFsType(),
                                                                  m_config->luksFileSystemType(),
                                                                  QString(),
                                                                  gs->value( "efiSystemPartition" ).toString(),
                                                                  room,
                                                                  swap };
        PartitionActions::doAutopartition( m_core, device, options );
    };

    // Room to hibernate where the computer can and the drive has space for it.
    if ( canHibernate() )
    {
        layOut( Config::SwapChoice::FullSwap, m_requiredBytes );
        if ( hasSwap( device ) )
        {
            return QString();
        }
    }
    // Otherwise a modest amount, never more than a tenth of the drive. The
    // smallest drive allowed already counts it, so it asks for no more room.
    layOut( Config::SwapChoice::SmallSwap, 0 );
    return QString();
}

QString
PilotViewStep::applyBeside( Device* device )
{
    const QJsonObject beside = m_request.value( "beside" ).toObject();
    const qint64 keep = qint64( beside.value( "keep" ).toDouble() );
    Partition* other = Calamares::Partition::findPartitionByPath( { device }, beside.value( "volume" ).toString() );

    Logger::Once once;
    if ( !other || !PartUtils::canBeResized( other, once ) )
    {
        stop( QStringLiteral( "cannot-share" ), QStringLiteral( "The other system cannot make room" ) );
        return QStringLiteral( "cannot-share" );
    }
    const qint64 least = qRound64( double( other->used() ) * KEEP_HEADROOM );
    const qint64 most = other->capacity() - m_requiredBytes - Calamares::GiBtoBytes( 2.1 );
    if ( other->used() < 0 || keep < least || keep > most )
    {
        stop( QStringLiteral( "cannot-share" ), QStringLiteral( "The requested sizes do not fit" ) );
        return QStringLiteral( "cannot-share" );
    }

    // The existing startup volume is reused. Without exactly one on this drive
    // there is no safe choice to make on the person's behalf.
    QList< Partition* > startup;
    const auto all = m_core->efiSystemPartitions();
    for ( Partition* candidate : all )
    {
        if ( Calamares::Partition::findPartitionByPath( { device }, candidate->partitionPath() ) )
        {
            startup.append( candidate );
        }
    }
    if ( startup.count() != 1 )
    {
        stop( QStringLiteral( "cannot-share" ), QStringLiteral( "The drive has no single startup volume to share" ) );
        return QStringLiteral( "cannot-share" );
    }
    const qint64 room = startup.first()->available();
    if ( room >= 0 && room < STARTUP_ROOM )
    {
        stop( QStringLiteral( "cannot-share" ), QStringLiteral( "The startup volume is full" ) );
        return QStringLiteral( "cannot-share" );
    }

    // What follows is ChoicePage::doAlongsideApply() and ChoicePage::onLeave().
    // The room that is freed gets the layout for a shared drive, which has no
    // startup volume of its own.
    m_config->setInstallChoice( Config::InstallChoice::Alongside );
    if ( !m_besideLayout.isEmpty() )
    {
        m_core->partitionLayout().init( m_config->defaultFsType(), m_besideLayout );
    }
    const qint64 first = other->firstSector();
    const qint64 oldLast = other->lastSector();
    const qint64 newLast = first + keep / device->logicalSize();
    const auto roles = other->roles();
    auto* parent = other->parent();
    m_core->resizePartition( device, other, first, newLast );
    m_core->layoutApply( device, newLast + 2, oldLast, m_config->luksFileSystemType(), QString(), parent, roles );
    PartitionInfo::setMountPoint(
        startup.first(),
        Calamares::JobQueue::instance()->globalStorage()->value( "efiSystemPartition" ).toString() );
    return QString();
}

void
PilotViewStep::advance()
{
    // Walk Calamares through its steps as its Next button would, giving each
    // stock step its answers when it becomes current.
    auto* manager = Calamares::ViewManager::instance();
    for ( int guard = 0; guard < 32; ++guard )
    {
        Calamares::ViewStep* step = manager->currentStep();
        if ( !step )
        {
            stop( QStringLiteral( "engine" ), QStringLiteral( "Calamares has no current step" ) );
            return;
        }
        if ( qobject_cast< Calamares::ExecutionViewStep* >( step ) )
        {
            report( { { "event", "started" } } );
            return;
        }
        const QString problem = applyStep( step );
        if ( !problem.isEmpty() )
        {
            stop( QStringLiteral( "bad-request" ), problem, step->moduleInstanceKey().toString() );
            return;
        }
        if ( !step->isNextEnabled() || !step->isAtEnd() )
        {
            stop( QStringLiteral( "engine" ),
                  QStringLiteral( "A step is not ready" ),
                  step->moduleInstanceKey().toString() );
            return;
        }
        manager->next();
    }
    stop( QStringLiteral( "engine" ), QStringLiteral( "Calamares did not reach the install" ) );
}

QString
PilotViewStep::applyStep( Calamares::ViewStep* step )
{
    const QString module = step->moduleInstanceKey().module();
    QObject* settings = settingsOf( step );
    if ( module == QLatin1String( "users" ) )
    {
        const QJsonObject user = m_request.value( "user" ).toObject();
        if ( !settings )
        {
            return QStringLiteral( "The account step has no settings" );
        }
        settings->setProperty( "fullName", user.value( "name" ).toString() );
        settings->setProperty( "loginName", user.value( "login" ).toString() );
        settings->setProperty( "hostname", user.value( "computer" ).toString() );
        settings->setProperty( "userPassword", user.value( "password" ).toString() );
        settings->setProperty( "userPasswordSecondary", user.value( "password" ).toString() );
        if ( !settings->property( "ready" ).toBool() )
        {
            return QStringList { settings->property( "loginNameStatus" ).toString(),
                                 settings->property( "hostnameStatus" ).toString(),
                                 settings->property( "userPasswordMessage" ).toString() }
                .join( ' ' )
                .simplified();
        }
    }
    else if ( module == QLatin1String( "keyboard" ) )
    {
        const QJsonObject keyboard = m_request.value( "keyboard" ).toObject();
        if ( !settings || !selectByKey( settings, "keyboardLayoutsModel", keyboard.value( "layout" ).toString() )
             || !selectByKey( settings, "keyboardVariantsModel", keyboard.value( "variant" ).toString() ) )
        {
            return QStringLiteral( "Unknown keyboard layout" );
        }
    }
    return QString();
}

void
PilotViewStep::report( const QJsonObject& message )
{
    m_channel->write( QJsonDocument( message ).toJson( QJsonDocument::Compact ) + '\n' );
    m_channel->flush();
}

void
PilotViewStep::stop( const QString& code, const QString& message, const QString& details )
{
    if ( m_finished )
    {
        return;
    }
    m_finished = true;
    cError() << "LumenStep engine stopped:" << code << message << details;
    report( { { "event", "failed" }, { "code", code }, { "message", message }, { "details", details } } );
    // Calamares would wait here for someone to close its own error window.
    QCoreApplication::exit( 1 );
}

CALAMARES_PLUGIN_FACTORY_DEFINITION( PilotViewStepFactory, registerPlugin< PilotViewStep >(); )

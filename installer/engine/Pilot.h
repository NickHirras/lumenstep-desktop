/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef LUMENSTEP_PILOT_H
#define LUMENSTEP_PILOT_H

#include "DllMacro.h"
#include "utils/PluginFactory.h"
#include "viewpages/ViewStep.h"

#include <QJsonObject>
#include <QVariantList>

class Config;
class Device;
class Partition;
class PartitionCoreModule;
class QFile;

/** Calamares' partition step with no page of its own.
 *
 * Calamares runs hidden. This step reads one request, either "probe" or
 * "install", and reports on a private channel in JSON lines. A probe only
 * reads. An install hands the choices to Calamares' own code and then lets
 * Calamares run its normal sequence of jobs.
 */
class PLUGINDLLEXPORT PilotViewStep : public Calamares::ViewStep
{
    Q_OBJECT

public:
    explicit PilotViewStep( QObject* parent = nullptr );
    ~PilotViewStep() override;

    QString prettyName() const override;
    QWidget* widget() override;

    bool isNextEnabled() const override;
    bool isBackEnabled() const override;
    bool isAtBeginning() const override;
    bool isAtEnd() const override;

    Calamares::JobList jobs() const override;
    void setConfigurationMap( const QVariantMap& configurationMap ) override;

private:
    void proceed();
    void probe();
    void install();
    void advance();
    bool applyRegion();

    QString chooseDrive();
    QString applyErase( Device* device );
    QString applyBeside( Device* device );
    QString applyStep( Calamares::ViewStep* step );

    QJsonObject describe( Device* device ) const;
    QJsonObject describe( Device* device, const Partition* partition ) const;

    void report( const QJsonObject& message );
    void stop( const QString& code, const QString& message, const QString& details = QString() );

    Config* m_config;
    PartitionCoreModule* m_core;
    QWidget* m_widget;
    QFile* m_channel;
    QJsonObject m_request;
    QVariantList m_besideLayout;
    qint64 m_requiredBytes = 0;
    bool m_scanned = false;
    bool m_loaded = false;
    bool m_started = false;
    bool m_ready = false;
    bool m_finished = false;
};

CALAMARES_PLUGIN_FACTORY_DECLARATION( PilotViewStepFactory )

#endif

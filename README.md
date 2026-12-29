# Home Assistant Add-on: TeslaMate

A self-hosted data logger for your Tesla 🚘

## About

[TeslaMate][teslamate] is a powerful, self-hosted data logger for your Tesla.

- Written in **[Elixir][elixir]**
- Data is stored in a **PostgreSQL** database
- Visualization and data analysis with **Grafana**
- Vehicle data is published to a local **MQTT** Broker

This add-on allows you to run [TeslaMate][teslamate] on your Home Assistant server based on the the official TeslaMate [docker image][docker].

This add-on is a fork of the unmaintained add-on at <https://github.com/matt-FFFFFF/hassio-addon-teslamate>.
Thanks to @matt-FFFFFF for maintaining this add-on in the past.

[![Sponsor me to maintain this add-on][sponsor-badge]](https://github.com/sponsors/lildude)

![TeslaMate Version][teslamate-version]
![Ingress][ingres-badge]
![Supported Architectures][archs]

## Requirements

**TeslaMate v2 needs a PostgreSQL 16.7 or 17.3 or later database.**
I recommend using the [PostgreSQL 17 add-on][alexbelgium-postgres] from @alexbelgium's repository, or [TimescaleDB][timescaledb] (for advanced users), if you aren't already using PostgreSQL.

To get the full experience, it is recommended that you also install the community [Grafana add-on][grafana-addon] and [MQTT integration][mqtt].

## About this fork

This is a fork of [lildude/ha-addon-teslamate][upstream] that lets you choose the TeslaMate version in the add-on configuration: pin an exact version, or select `latest` to move to the newest release whenever the add-on starts.
See [TeslaMate version][docs-version] for how it works and what to watch out for.

## Installation

1. Add this repository to the Home Assistant add-on store, either with the button below or by opening the store, clicking the three dots, choosing "Repositories" and adding `https://github.com/mattbsea/ha-addon-teslamate`.

   [![Open add-on repo on your Home Assistant instance][repo-btn]][addon]

1. Install "TeslaMate (version pin)". Home Assistant builds the add-on on your machine, which takes a few minutes.
1. Install the PostgreSQL add-on and configure and start it, if you wish to use this add-on. The database name isn't important here as the TeslaMate add-on will create the database you name in the settings if it doesn't exist.
1. Configure Grafana as detailed in this add-on's documentation.
1. Enter your PostgreSQL configuration information.
1. Enter your Grafana configuration information.
1. Enter your MQTT configuration information.
1. Click the `Save` button to store your configuration.
1. Start the add-on.
1. Check the logs of the add-on to see if everything went well.
1. Click the `OPEN WEB UI` button to open TeslaMate.

If you already run the upstream TeslaMate add-on, follow [Moving from the upstream add-on](#moving-from-the-upstream-add-on) instead of configuring this one from scratch.

## Moving from the upstream add-on

This fork installs as a **separate add-on**, next to the upstream one. Your data is in your PostgreSQL database, not in the add-on, so moving means pointing this add-on at the same database.
**Only one TeslaMate may run against a database**: never run both add-ons at once.

1. Take a full Home Assistant backup, and a backup of the TeslaMate database as described in the [TeslaMate documentation][teslamate-backup]. A Home Assistant backup of the add-on alone does not include an external database.
1. Add this repository and install "TeslaMate (version pin)" as described above. Don't start it yet.
1. Open the old add-on's configuration, click the three dots and select "Edit in YAML". Copy everything, including `encryption_key`: without the same key this add-on cannot read your stored Tesla tokens.
1. Stop the old add-on, and turn off its "Start on boot" and "Watchdog" switches so it cannot start again.
1. Open this add-on's configuration, select "Edit in YAML", replace all of it with what you copied and save.
1. Check `teslamate_version`. If the old add-on ran a newer TeslaMate than the one selected here, select at least that version.
1. Start this add-on and check its log.
1. This add-on has its own ingress address, so update the "Web App" URL in TeslaMate's settings, or the links in your Grafana dashboards will still point at the old add-on. See "TeslaMate Configuration" in the documentation. Turn on "Show in sidebar" if you want it there.
1. Once everything works, uninstall the old add-on.

## Upgrading this add-on from v1 to v2

TeslaMate v2 introduced a hard requirement on the version of PostgreSQL database.
**You will need to use PostgreSQL 16.7 or 17.3 or later.**
If you are currently using an earlier version of PostgreSQL, you will need to backup your TeslaMate data, upgrade the database, and then restore the data.
You can find details on how to do this in the "_Migrate TeslaMate to a Different Postres Server_" section of this add-on's documentation tab or in the [DOCS.md][docs-md] file in the add-on repository.

[addon]: https://my.home-assistant.io/redirect/supervisor_add_addon_repository/?repository_url=https%3A%2F%2Fgithub.com%2Fmattbsea%2Fha-addon-teslamate
[alexbelgium-postgres]: https://github.com/alexbelgium/hassio-addons/tree/master/postgres_17
[archs]: https://img.shields.io/badge/dynamic/json?color=green&label=Arch&query=%24.arch&url=https%3A%2F%2Fraw.githubusercontent.com%2Fmattbsea%2Fha-addon-teslamate%2Fmain%2Fconfig.json
[docker]: https://hub.docker.com/r/teslamate/teslamate
[docs-md]: https://github.com/mattbsea/ha-addon-teslamate/blob/main/DOCS.md#migrate-teslamate-to-a-different-postgresql-server
[docs-version]: https://github.com/mattbsea/ha-addon-teslamate/blob/main/DOCS.md#teslamate-version
[elixir]: https://elixir-lang.org/
[grafana-addon]: https://github.com/hassio-addons/addon-grafana
[ingres-badge]: https://img.shields.io/badge/dynamic/json?label=Ingress&query=%24.ingress&url=https%3A%2F%2Fraw.githubusercontent.com%2Fmattbsea%2Fha-addon-teslamate%2Fmain%2Fconfig.json
[mqtt]: https://www.home-assistant.io/integrations/mqtt
[repo-btn]: https://my.home-assistant.io/badges/supervisor_add_addon_repository.svg
[sponsor-badge]: https://img.shields.io/badge/Sponsor_Me-%E2%9D%A4-ec6cb9?logo=GitHub
[teslamate-backup]: https://docs.teslamate.org/docs/maintenance/backup_restore
[teslamate-version]: https://img.shields.io/badge/dynamic/regex?url=https%3A%2F%2Fgithub.com%2Fmattbsea%2Fha-addon-teslamate%2Fblob%2Fmain%2FDockerfile&search=teslamate_version%3D(%3F%3Ccurrent_ver%3E%5Cd%2B%5C.%5Cd%2B%5C.%5Cd%2B)&replace=%241&label=TeslaMate%20Version
[teslamate]: https://github.com/teslamate-org/teslamate/
[timescaledb]: https://github.com/expaso/hassos-addon-timescaledb
[upstream]: https://github.com/lildude/ha-addon-teslamate

# CityDrive: robotaxi fleet database

CityDrive is a relational
database for a city-wide fleet of autonomous taxis in Greater Sudbury, Ontario, with an interactive
fleet simulator built from the same data.


## Check the simulator now!!!
[(https://github.com/pathinvyas/CityDrive/deployments/github-pages)](https://pathinvyas.github.io/CityDrive/)


## What is in this repository

| Folder | Contents |
|---|---|
| `db/` | `schema.sql` (29 tables), `seed.sql` (sample data), `queries.sql` (Part 1: 12 demonstration queries; Part 2: views, HAVING, joins, subqueries, functions, INSERT/UPDATE/DELETE, ALTER, trigger, procedure), `setup_local.sql` (optional local database and user) |
| `report/` | The project report (ERD, keys, normalization, relational algebra, query output, simulator section) |
| `simulator/` | The interactive fleet simulator (a single HTML file) plus optional tools |

## The database

MariaDB 10.6, InnoDB, 29 tables in eight subsystems. It uses primary and foreign keys, CHECK
constraints, ENUM domains, generated columns, composite foreign keys and spatial (GIS) columns.
The queries use joins, aggregation, window functions, a recursive CTE and `FOR UPDATE SKIP LOCKED`.

`schema.sql` contains no `CREATE DATABASE`, so it loads into whichever database is selected:

    mysql -u <user> -p
    MariaDB> use <your_database>;
    MariaDB> source db/schema.sql;
    MariaDB> source db/seed.sql;
    MariaDB> source db/queries.sql;

`queries.sql` starts with `USE citydrive;`. Remove or change that line to run it in a different
database.

## The simulator

Open `simulator/CityDrive Fleet Simulator.html` in a browser. See `simulator/README.md` for how it is
linked to the database and for the optional refresh and live-API tools.

#
#   DBD::FirebirdPP::Messages - the texts of Firebird's error codes
#
#   Made by inc/pp-messages.pl: do not edit. The server sends codes; their
#   texts, SQLCODEs and SQLSTATEs, which the client library has in
#   firebird.msg, are from the Firebird sources (src/include/firebird/impl/msg).
#
#   The contents below __DATA__ are subject to the Initial Developer's Public
#   License Version 1.0; you may obtain a copy of the License at
#   http://www.ibphoenix.com/main.nfs?a=ibphoenix&page=ibp_idpl.
#   The Original Code was created by Adriano dos Santos Fernandes for the
#   Firebird Open Source RDBMS project. Copyright (c) 2021 Adriano dos Santos
#   Fernandes and all contributors. All Rights Reserved.
#

package DBD::FirebirdPP::Messages;

use strict;
use warnings;

# (read when the module loads, which is at the first error: not later, as a
# forked process would share the file position)
my %messages;
{
    local ( $_, $/ ) = ( undef, "\n" );
    while (<DATA>) {
        chomp;
        my ( $code, @m ) = split /\|/, $_, 4;
        $messages{$code} = \@m;
    }
    close DATA;
}

# [ SQLCODE, SQLSTATE, text ] of a code, or nothing
sub get { return $messages{ $_[0] } }

1;

__DATA__
335544321|-802|22000|arithmetic exception, numeric overflow, or string truncation
335544322|-901|HY000|invalid database key
335544323|-922|HY000|file @1 is not a valid database
335544324|-904|08003|invalid database handle (no active connection)
335544325|-924|HY000|bad parameters on attach or create database
335544326|-901|HY000|unrecognized database parameter block
335544327|-901|42000|invalid request handle
335544328|-901|42000|invalid BLOB handle
335544329|-901|42000|invalid BLOB ID
335544330|-901|HY000|invalid parameter in transaction parameter block
335544331|-901|HY000|invalid format for transaction parameter block
335544332|-901|HY000|invalid transaction handle (expecting explicit transaction start)
335544333|-902|XX000|internal Firebird consistency check (@1)
335544334|-413|22018|conversion error from string "@1"
335544335|-902|XX001|database file appears corrupt (@1)
335544336|-913|40001|deadlock
335544337|-901|HY000|attempt to start more than @1 transactions
335544338|100|01000|no match for first value expression
335544339|-901|HY000|information type inappropriate for object specified
335544340|-901|HY000|no information of this type available for object specified
335544341|-901|HY000|unknown information item
335544342|-901|27000|action cancelled by trigger (@1) to preserve data integrity
335544343|-104|HY000|invalid request BLR at offset @1
335544344|-902|08001|I/O error during "@1" operation for file "@2"
335544345|-901|40001|lock conflict on no wait transaction
335544346|-902|XX001|corrupt system table
335544347|-625|23000|validation error for column @1, value "@2"
335544348|-508|22000|no current record for fetch operation
335544349|-803|23000|attempt to store duplicate value (visible to active transactions) in unique index "@1"
335544350|-901|HY000|program attempted to exit without finishing database
335544351|-607|42000|unsuccessful metadata update
335544352|-551|28000|no permission for @1 access to @2 @3
335544353|-901|HY000|transaction is not in limbo
335544354|100|01000|invalid database key
335544355|-901|HY000|BLOB was not closed
335544356|-820|HY000|metadata is obsolete
335544357|-901|01002|cannot disconnect database with open transactions (@1 active)
335544358|-901|HY000|message length error (encountered @1, expected @2)
335544359|-151|42000|attempted update of read-only column @1
335544360|-150|42000|attempted update of read-only table
335544361|-817|25006|attempted update during read-only transaction
335544362|-150|42000|cannot update read-only view @1
335544363|-901|25000|no transaction for request
335544364|-901|HY000|request synchronization error
335544365|-901|HY000|request referenced an unavailable database
335544366|101|01000|segment buffer length shorter than expected
335544367|100|01000|attempted retrieval of more segments than exist
335544368|-402|HY000|attempted invalid operation on a BLOB
335544369|-901|HY000|attempted read of a new, open BLOB
335544370|-901|HY000|attempted action on BLOB outside transaction
335544371|-817|HY000|attempted write to read-only BLOB
335544372|-901|HY000|attempted reference to BLOB in unavailable database
335544373|-902|HY000|operating system directive @1 failed
335544374|-596|HY109|attempt to fetch past the last record in a record stream
335544375|-904|08001|unavailable database
335544376|-901|HY000|table @1 was omitted from the transaction reserving list
335544377|-901|HY000|request includes a DSRI extension not supported in this implementation
335544378|-901|0A000|feature is not supported
335544379|-820|HY000|unsupported on-disk structure for file @1; found @2.@3, support @4.@5
335544380|-804|07002|wrong number of arguments on call
335544381|-904|54000|Implementation limit exceeded
335544382|-901|HY000|@1
335544383|-901|HY000|unrecoverable conflict with limbo transaction @1
335544384|-902|XX000|internal error
335544385|-902|XX000|internal error
335544386|-904|HY000|too many requests
335544387|-902|XX000|internal error
335544388|-902|54000|block size exceeds implementation restriction
335544389|-904|HY001|buffer exhausted
335544390|-104|HY000|BLR syntax error: expected @1 at offset @2, encountered @3
335544391|-904|HY000|buffer in use
335544392|-901|XX000|internal error
335544393|-904|HY000|request in use
335544394|-902|HY000|incompatible version of on-disk structure
335544395|-219|42S02|table @1 is not defined
335544396|-205|42S22|column @1 is not defined in table @2
335544397|-902|XX000|internal error
335544398|-902|XX000|internal error
335544399|-902|XX000|internal error
335544400|-902|XX000|internal error
335544401|-902|XX000|internal error
335544402|-902|XX000|internal error
335544403|-689|42000|page @1 is of wrong type (expected @2, found @3)
335544404|-902|XX000|database corrupted
335544405|-902|42000|checksum error on database page @1
335544406|-902|XX002|index is broken
335544407|-901|HY000|database handle not zero
335544408|-901|25000|transaction handle not zero
335544409|-902|25000|transaction--request mismatch (synchronization error)
335544410|-902|HY000|bad handle count
335544411|-902|HY000|wrong version of transaction parameter block
335544412|-902|HY000|unsupported BLR version (expected @1, encountered @2)
335544413|-902|HY000|wrong version of database parameter block
335544414|-402|42000|BLOB and array data types are not supported for @1 operation
335544415|-902|XX001|database corrupted
335544416|-902|XX000|internal error
335544417|-902|XX000|internal error
335544418|-901|25000|transaction in limbo
335544419|-901|25000|transaction not in limbo
335544420|-901|25000|transaction outstanding
335544421|-923|08004|connection rejected by remote interface
335544422|-902|XX000|internal error
335544423|-902|XX000|internal error
335544424|-904|HY000|no lock manager available
335544425|-104|HY000|context already in use (BLR error)
335544426|-104|HY000|context not defined (BLR error)
335544427|-402|42000|data operation not supported
335544428|-901|HY000|undefined message number
335544429|-104|HY000|undefined parameter number
335544430|-904|HY001|unable to allocate memory from operating system
335544431|-901|HY000|blocking signal has been received
335544432|-902|40001|lock manager error
335544433|-924|HY000|communication error with journal "@1"
335544434|-664|42000|key size exceeds implementation restriction for index "@1"
335544435|-407|HY000|null segment of UNIQUE KEY
335544436|-902|00000|SQL error code = @1
335544437|-820|HY000|wrong DYN version
335544438|-172|39000|function @1 is not defined
335544439|-171|39000|function @1 could not be matched
335544441|-924|08007|database detach completed with errors
335544442|-901|HY000|database system cannot read argument @1
335544443|-901|HY000|database system cannot write argument @1
335544444|-817|42000|operation not supported
335544445|-677|42000|@1 extension error
335544446|-150|42000|not updatable
335544447|-926|25S02|no rollback performed
335544450|-901|HY000|@1
335544451|-904|40001|update conflicts with concurrent update
335544452|-906|HY000|product @1 is not licensed
335544453|-904|42000|object @1 is in use
335544454|-413|HY000|filter not found to convert type @1 to type @2
335544455|-904|00000|cannot attach active shadow file
335544456|-104|HY000|invalid slice description language at offset @1
335544457|-406|42000|subscript out of bounds
335544458|-171|42000|column not array or invalid dimensions (expected @1, encountered @2)
335544459|-911|HY000|record from transaction @1 is stuck in limbo
335544460|-904|HY000|a file in manual shadow @1 is unavailable
335544461|-923|HY000|secondary server attachments cannot validate databases
335544462|-923|HY000|secondary server attachments cannot start journaling
335544463|-204|42000|generator @1 is not defined
335544464|-923|HY000|secondary server attachments cannot start logging
335544465|-685|42000|invalid BLOB type for operation
335544466|-530|23000|violation of FOREIGN KEY constraint "@1" on table "@2"
335544467|-820|HY000|minor version too high found @1 expected @2
335544468|-901|00000|transaction @1 is @2
335544469|-532|25000|transaction marked invalid and cannot be committed
335544470|-902|HY000|cache buffer for page @1 invalid
335544471|-902|42S12|there is no index in table @1 with id @2
335544472|-902|28000|Your user name and password are not defined. Ask your database administrator to set up a Firebird login.
335544473|-823|HY111|invalid bookmark handle
335544474|-824|HY000|invalid lock level @1
335544475|-615|40001|lock on table @1 conflicts with existing lock
335544476|-615|40001|requested record lock conflicts with existing lock
335544477|-692|54000|maximum indexes per table (@1) exceeded
335544478|-902|HY000|enable journal for database before starting online dump
335544479|-902|HY000|online dump failure. Retry dump
335544480|-902|HY000|an online dump is already in progress
335544481|-902|HY000|no more disk/tape space.  Cannot continue online dump
335544482|-902|HY000|journaling allowed only if database has Write-ahead Log
335544483|-902|HY000|maximum number of online dump files that can be specified is 16
335544484|-902|HY000|error in opening Write-ahead Log file during recovery
335544485|-901|26000|invalid statement handle
335544486|-902|HY000|Write-ahead log subsystem failure
335544487|-230|HY000|WAL Writer error
335544488|-231|HY000|Log file header of @1 too small
335544489|-232|HY000|Invalid version of log file @1
335544490|-233|HY000|Log file @1 not latest in the chain but open flag still set
335544491|-234|HY000|Log file @1 not closed properly; database recovery may be required
335544492|-235|HY000|Database name in the log file @1 is different
335544493|-236|HY000|Unexpected end of log file @1 at offset @2
335544494|-237|HY000|Incomplete log record at offset @1 in log file @2
335544495|-238|HY000|Log record header too small at offset @1 in log file @2
335544496|-239|HY000|Log block too small at offset @1 in log file @2
335544497|-240|HY000|Illegal attempt to attach to an uninitialized WAL segment for @1
335544498|-241|HY000|Invalid WAL parameter block option @1
335544499|-242|HY000|Cannot roll over to the next log file @1
335544500|-243|HY000|database does not use Write-ahead Log
335544501|-615|HY000|cannot drop log file when journaling is enabled
335544502|-204|HY000|reference to invalid stream number
335544503|-244|HY000|WAL subsystem encountered error
335544504|-245|XX000|WAL subsystem corrupted
335544505|-902|HY000|must specify archive file when enabling long term journal for databases with round-robin log files
335544506|-902|HY000|database @1 shutdown in progress
335544507|-615|42000|refresh range number @1 already in use
335544508|-834|42000|refresh range number @1 not found
335544509|-204|2C000|CHARACTER SET @1 is not defined
335544510|-901|40001|lock time-out on wait transaction
335544511|-204|42000|procedure @1 is not defined
335544512|-170|07001|Input parameter mismatch for procedure @1
335544513|-246|XX000|Database @1: WAL subsystem bug for pid @2 @3
335544514|-247|HY000|Could not expand the WAL segment for database @1
335544515|-204|HY000|status code @1 unknown
335544516|-204|HY000|exception @1 not defined
335544517|-836|HY000|exception @1
335544518|-837|HY013|restart shared cache manager
335544519|-825|HY000|invalid lock handle
335544520|-902|HY000|long-term journaling already enabled
335544521|-248|HY000|Unable to roll over please see Firebird log.
335544522|-249|HY000|WAL I/O error.  Please see Firebird log.
335544523|-250|HY000|WAL writer - Journal server communication error.  Please see Firebird log.
335544524|-251|HY000|WAL buffers cannot be increased.  Please see Firebird log.
335544525|-252|HY000|WAL setup error.  Please see Firebird log.
335544526|-253|HY000|obsolete
335544527|-254|HY000|Cannot start WAL writer for the database @1
335544528|-902|HY000|database @1 shutdown
335544529|-553|28000|cannot modify an existing user privilege
335544530|-616|42000|Cannot delete PRIMARY KEY being used in FOREIGN KEY definition.
335544531|-291|42000|Column used in a PRIMARY constraint must be NOT NULL.
335544532|-204|42000|Name of Referential Constraint not defined in constraints table.
335544533|-660|42000|Non-existent PRIMARY or UNIQUE KEY specified for FOREIGN KEY.
335544534|-292|42000|Cannot update constraints (RDB$REF_CONSTRAINTS).
335544535|-293|44000|Cannot update constraints (RDB$CHECK_CONSTRAINTS).
335544536|-294|44000|Cannot delete CHECK constraint entry (RDB$CHECK_CONSTRAINTS)
335544537|-618|42000|Cannot delete index segment used by an Integrity Constraint
335544538|-618|42000|Cannot update index segment used by an Integrity Constraint
335544539|-616|42000|Cannot delete index used by an Integrity Constraint
335544540|-616|42000|Cannot modify index used by an Integrity Constraint
335544541|-616|44000|Cannot delete trigger used by a CHECK Constraint
335544542|-617|44000|Cannot update trigger used by a CHECK Constraint
335544543|-616|23000|Cannot delete column being used in an Integrity Constraint.
335544544|-617|23000|Cannot rename column being used in an Integrity Constraint.
335544545|-295|42000|Cannot update constraints (RDB$RELATION_CONSTRAINTS).
335544546|-150|42000|Cannot define constraints on views
335544547|-296|42000|internal Firebird consistency check (invalid RDB$CONSTRAINT_TYPE)
335544548|-831|42S11|Attempt to define a second PRIMARY KEY for the same table
335544549|-607|HY000|cannot modify or erase a system trigger
335544550|-552|28000|only the owner of a table may reassign ownership
335544551|-204|01007|could not find object for GRANT
335544552|-205|01007|could not find column for GRANT
335544553|-552|01007|user does not have GRANT privileges for operation
335544554|-84|28000|object has non-SQL security class defined
335544555|-84|28000|column has non-SQL security class defined
335544556|-255|HY000|Write-ahead Log without shared cache configuration not allowed
335544557|-902|HY000|database shutdown unsuccessful
335544558|-297|23000|Operation violates CHECK constraint @1 on view or table @2
335544559|-901|HY000|invalid service handle
335544560|-838|HY000|database @1 shutdown in @2 seconds
335544561|-901|HY000|wrong version of service parameter block
335544562|-901|42000|unrecognized service parameter block
335544563|-901|HY000|service @1 is not defined
335544564|-902|HY000|long-term journaling not enabled
335544565|-314|22018|Cannot transliterate character between character sets
335544566|-257|HY000|WAL defined; Cache Manager must be started first
335544567|-258|HY000|Overflow log specification required for round-robin log
335544568|-204|42000|Implementation of text subtype @1 not located.
335544569|-902|42000|Dynamic SQL Error
335544570|-104|42000|Invalid command
335544571|-103|HY004|Data type for constant unknown
335544572|-504|HY015|Invalid cursor reference
335544573|-204|HY004|Data type unknown
335544574|-502|34000|Invalid cursor declaration
335544575|-510|24000|Cursor @1 is not updatable
335544576|-502|24000|Attempt to reopen an open cursor
335544577|-501|24000|Attempt to reclose a closed cursor
335544578|-206|42S22|Column unknown
335544579|-104|XX000|Internal error
335544580|-204|42S02|Table unknown
335544581|-204|42000|Procedure unknown
335544582|-518|42000|Request unknown
335544583|-804|07002|SQLDA error
335544584|-804|21S01|Count of read-write columns does not equal count of values
335544585|-826|HY000|Invalid statement handle
335544586|-804|39000|Function unknown
335544587|-206|42000|Column is not a BLOB
335544588|-204|22021|COLLATION @1 for CHARACTER SET @2 is not defined
335544589|-204|22021|COLLATION @1 is not valid for specified CHARACTER SET
335544590|-104|42000|Option specified more than once
335544591|-104|25000|Unknown transaction option
335544592|-104|HY000|Invalid array reference
335544593|-604|54000|Array declared with too many dimensions
335544594|-604|42000|Illegal array dimension range
335544595|-204|HY000|Trigger unknown
335544596|-206|42000|Subselect illegal in this context
335544597|-531|42000|Cannot prepare a CREATE DATABASE/SCHEMA statement
335544598|-157|42000|must specify column name for view select expression
335544599|-158|07002|number of columns does not match select list
335544600|-806|42000|Only simple column names permitted for VIEW WITH CHECK OPTION
335544601|-807|42000|No WHERE clause for VIEW WITH CHECK OPTION
335544602|-808|42000|Only one table allowed for VIEW WITH CHECK OPTION
335544603|-809|42000|DISTINCT, GROUP or HAVING not permitted for VIEW WITH CHECK OPTION
335544604|-832|42000|FOREIGN KEY column count does not match PRIMARY KEY
335544605|-810|42000|No subqueries permitted for VIEW WITH CHECK OPTION
335544606|-833|42000|expression evaluation not supported
335544607|-599|HY000|gen.c: node not supported
335544608|-104|42000|Unexpected end of command
335544609|-901|42000|INDEX @1
335544610|-901|22000|EXCEPTION @1
335544611|-901|42000|COLUMN @1
335544612|-104|42000|Token unknown
335544613|-901|42000|union not supported
335544614|-901|42000|Unsupported DSQL construct
335544615|-830|42000|column used with aggregate
335544616|-829|42S22|invalid column reference
335544617|-208|42000|invalid ORDER BY clause
335544618|-171|HY000|Return mode by value not allowed for this data type
335544619|-170|38000|External functions cannot have more than 10 parameters
335544620|-204|42000|alias @1 conflicts with an alias in the same statement
335544621|-204|42000|alias @1 conflicts with a procedure in the same statement
335544622|-204|42000|alias @1 conflicts with a table in the same statement
335544623|-901|42000|Illegal use of keyword VALUE
335544624|-663|42000|segment count of 0 defined for index @1
335544625|-599|HY000|A node name is not permitted in a secondary, shadow, cache or log file name
335544626|-901|00000|TABLE @1
335544627|-901|42000|PROCEDURE @1
335544628|-660|42000|cannot create index @1
335544629|-259|HY000|Write-ahead Log with shadowing configuration not allowed
335544630|-616|42000|there are @1 dependencies
335544631|-663|54011|too many keys defined for index @1
335544632|-597|42000|Preceding file did not specify length, so @1 must include starting page number
335544633|-598|HY000|Shadow number must be a positive integer
335544634|-104|42000|Token unknown - line @1, column @2
335544635|-204|42S02|there is no alias or table named @1 at this scope level
335544636|-204|42000|there is no index @1 for table @2
335544637|-281|HY000|table or procedure @1 is not referenced in plan
335544638|-282|HY000|table or procedure @1 is referenced more than once in plan; use aliases to distinguish
335544639|-283|HY000|table or procedure @1 is referenced in the plan but not the from list
335544640|-204|22021|Invalid use of CHARACTER SET or COLLATE
335544641|-901|42000|Specified domain or source column @1 does not exist
335544642|-284|42000|index @1 cannot be used in the specified plan
335544643|-282|42000|the table @1 is referenced twice; use aliases to differentiate
335544644|-596|HY109|attempt to fetch before the first record in a record stream
335544645|-595|HY000|the current position is on a crack
335544646|-601|HY000|database or file exists
335544647|-401|42000|invalid comparison operator for find operation
335544648|-924|HY000|Connection lost to pipe server
335544649|-835|42000|bad checksum
335544650|-689|HY000|wrong page type
335544651|-816|42000|Cannot insert because the file is readonly or is on a read only medium.
335544652|-811|21000|multiple rows in singleton select
335544653|-902|28000|cannot attach to password database
335544654|-902|28000|cannot start transaction for password database
335544655|-827|42000|invalid direction for find operation
335544656|-901|HY000|variable @1 conflicts with parameter in same procedure
335544657|-607|HY000|Array/BLOB/DATE data types not allowed in arithmetic
335544658|-155|42000|@1 is not a valid base table of the specified view
335544659|-282|42000|table or procedure @1 is referenced twice in view; use an alias to distinguish
335544660|-282|42000|view @1 has more than one base table; use aliases to distinguish
335544661|-904|54000|cannot add index, index root page is full.
335544662|-204|42000|BLOB SUB_TYPE @1 is not defined
335544663|-693|54001|Too many concurrent executions of the same request
335544664|-637|42000|duplicate specification of @1 - not supported
335544665|-803|23000|violation of PRIMARY or UNIQUE KEY constraint "@1" on table "@2"
335544666|-901|HY000|server version too old to support all CREATE DATABASE options
335544667|-909|HY000|drop database completed with errors
335544668|-84|42000|procedure @1 does not return any values
335544669|-313|07002|count of column list and variable list do not match
335544670|-685|42000|attempt to index BLOB column in index @1
335544671|-685|42000|attempt to index array column in index @1
335544672|-663|42000|too few key columns found for index @1 (incorrect column name?)
335544673|-901|HY000|cannot delete
335544674|-616|42000|last column in a table cannot be deleted
335544675|-901|HY000|sort error
335544676|-904|HY001|sort error: not enough memory
335544677|-841|54000|too many versions
335544678|-828|HY000|invalid key position
335544679|-690|HY000|segments not allowed in expression index @1
335544680|-600|XX000|sort error: corruption in data structure
335544681|-691|54000|new record size of @1 bytes is too big
335544682|-605|42000|Inappropriate self-reference of column
335544683|-904|54001|request depth exceeded. (Recursive definition?)
335544684|-694|42S22|cannot access column @1 in view @2
335544685|-162|HY000|dbkey not available for multi-table views
335544686|-839|HY000|journal file wrong format
335544687|-840|HY000|intermediate journal file full
335544688|-519|24000|The prepare statement identifies a prepare statement with an open cursor
335544689|-999|HY000|Firebird error
335544690|-260|HY013|Cache redefined
335544691|-239|HY013|Insufficient memory to allocate page buffer cache
335544692|-260|HY000|Log redefined
335544693|-239|HY000|Log size too small
335544694|-239|HY000|Log partition size too small
335544695|-261|HY000|Partitions not supported in series of log file specification
335544696|-261|HY000|Total length of a partitioned log must be specified
335544697|-842|HY104|Precision must be from 1 to 18
335544698|-842|HY104|Scale must be between zero and precision
335544699|-842|22003|Short integer expected
335544700|-842|22003|Long integer expected
335544701|-842|22003|Unsigned short integer expected
335544702|-105|22025|Invalid ESCAPE sequence
335544703|-901|HY000|service @1 does not have an associated executable
335544704|-901|08006|Failed to locate host machine.
335544705|-901|HY000|Undefined service @1/@2.
335544706|-901|08001|The specified name was not found in the hosts file or Domain Name Services.
335544707|-552|01007|user does not have GRANT privileges on base table/view for operation
335544708|-203|42702|Ambiguous column reference.
335544709|-104|42000|Invalid aggregate reference
335544710|-282|HY000|navigational stream @1 references a view with more than one base table
335544711|-901|HY007|Attempt to execute an unprepared dynamic SQL statement.
335544712|-842|42000|Positive value expected
335544713|-804|HY000|Incorrect values within SQLDA structure
335544714|-104|HY000|invalid blob id
335544715|-816|42000|Operation not supported for EXTERNAL FILE table @1
335544716|-901|HY000|Service is currently busy: @1
335544717|-902|HY013|stack size insufficent to execute current request
335544718|-827|42000|Invalid key for find operation
335544719|-901|08006|Error initializing the network software.
335544720|-901|HY000|Unable to load required library @1.
335544721|-902|08006|Unable to complete network request to host "@1".
335544722|-902|08006|Failed to establish a connection.
335544723|-902|08006|Error while listening for an incoming connection.
335544724|-902|08006|Failed to establish a secondary connection for event processing.
335544725|-902|08006|Error while listening for an incoming event connection request.
335544726|-902|08006|Error reading data from the connection.
335544727|-902|08006|Error writing data to the connection.
335544728|-616|42000|Cannot deactivate index used by an integrity constraint
335544729|-616|42000|Cannot deactivate index used by a PRIMARY/UNIQUE constraint
335544730|-104|HY000|Client/Server Express not supported in this release
335544732|-902|HY000|Access to databases on file servers is not supported.
335544733|-902|08001|Error while trying to create file
335544734|-902|08001|Error while trying to open file
335544735|-902|HY000|Error while trying to close file
335544736|-902|HY000|Error while trying to read from file
335544737|-902|HY000|Error while trying to write to file
335544738|-902|HY000|Error while trying to delete file
335544739|-902|HY000|Error while trying to access file
335544740|-901|38000|A fatal exception occurred during the execution of a user defined function.
335544741|-901|08006|connection lost to database
335544742|-901|28000|User cannot write to RDB$USER_PRIVILEGES
335544743|-104|42000|token size exceeds limit
335544744|-906|08001|Maximum user count exceeded.  Contact your database administrator.
335544745|-902|28000|Your login @1 is same as one of the SQL role name. Ask your database administrator to set up a valid Firebird login.
335544746|-607|42000|"REFERENCES table" without "(column)" requires PRIMARY KEY on referenced table
335544747|-85|28000|The username entered is too long.  Maximum length is 31 bytes.
335544748|-85|28000|The password specified is too long.  Maximum length is 8 bytes.
335544749|-85|28000|A username is required for this operation.
335544750|-85|28000|A password is required for this operation
335544751|-85|42000|The network protocol specified is invalid
335544752|-85|28000|A duplicate user name was found in the security database
335544753|-85|28000|The user name specified was not found in the security database
335544754|-85|28000|An error occurred while attempting to add the user.
335544755|-85|28000|An error occurred while attempting to modify the user record.
335544756|-85|28000|An error occurred while attempting to delete the user record.
335544757|-85|28000|An error occurred while updating the security database.
335544758|-904|HY000|sort record size of @1 bytes is too big
335544759|-204|42000|can not define a not null column with NULL as default value
335544760|-204|42000|invalid clause --- '@1'
335544761|-904|HY000|too many open handles to database
335544762|-904|HY000|size of optimizer block exceeded
335544763|-104|42000|a string constant is delimited by double quotes
335544764|-104|HY000|DATE must be changed to TIMESTAMP
335544765|-817|42000|attempted update on read-only database
335544766|-817|HY000|SQL dialect @1 is not supported in this database
335544767|-901|HY000|A fatal exception occurred during the execution of a blob filter.
335544768|-901|HY000|Access violation.  The code attempted to access a virtual address without privilege to do so.
335544769|-901|22000|Datatype misalignment.  The attempted to read or write a value that was not stored on a memory boundary.
335544770|-901|22000|Array bounds exceeded.  The code attempted to access an array element that is out of bounds.
335544771|-901|22000|Float denormal operand.  One of the floating-point operands is too small to represent a standard float value.
335544772|-901|22012|Floating-point divide by zero.  The code attempted to divide a floating-point value by zero.
335544773|-901|22000|Floating-point inexact result.  The result of a floating-point operation cannot be represented as a decimal fraction.
335544774|-901|22000|Floating-point invalid operand.  An indeterminant error occurred during a floating-point operation.
335544775|-901|22003|Floating-point overflow.  The exponent of a floating-point operation is greater than the magnitude allowed.
335544776|-901|22000|Floating-point stack check.  The stack overflowed or underflowed as the result of a floating-point operation.
335544777|-901|22003|Floating-point underflow.  The exponent of a floating-point operation is less than the magnitude allowed.
335544778|-901|22012|Integer divide by zero.  The code attempted to divide an integer value by an integer divisor of zero.
335544779|-901|22003|Integer overflow.  The result of an integer operation caused the most significant bit of the result to carry.
335544780|-901|HY000|An exception occurred that does not have a description.  Exception number @1.
335544781|-901|HY001|Stack overflow.  The resource requirements of the runtime stack have exceeded the memory available to it.
335544782|-901|HY000|Segmentation Fault. The code attempted to access memory without privileges.
335544783|-901|HY000|Illegal Instruction. The Code attempted to perform an illegal operation.
335544784|-901|HY000|Bus Error. The Code caused a system bus error.
335544785|-901|HY000|Floating Point Error. The Code caused an Arithmetic Exception or a floating point exception.
335544786|-901|42000|Cannot delete rows from external files.
335544787|-901|42000|Cannot update rows in external files.
335544788|-901|28000|Unable to perform operation
335544789|-105|42000|Specified EXTRACT part does not exist in input datatype
335544790|-551|28000|Service @1 requires SYSDBA permissions.  Reattach to the Service Manager using the SYSDBA account.
335544791|-902|HY000|The file @1 is currently in use by another process.  Try again later.
335544792|-904|HY000|Cannot attach to services manager
335544793|-817|42000|Metadata update statement is not allowed by the current database SQL dialect @1
335544794|-901|HY008|operation was cancelled
335544795|-902|HY000|unexpected item in service parameter block, expected @1
335544796|-104|HY000|Client SQL dialect @1 does not support reference to @2 datatype
335544797|-901|HY000|user name and password are required while attaching to the services manager
335544798|-104|42000|You created an indirect dependency on uncommitted metadata. You must roll back the current transaction.
335544799|-904|HY000|The service name was not specified.
335544800|-204|54001|Too many Contexts of Relation/Procedure/Views. Maximum allowed is 256
335544801|-901|22008|data type not supported for arithmetic
335544802|501|01000|Database dialect being changed from 3 to 1
335544803|-901|HY000|Database dialect not changed.
335544804|-901|HY000|Unable to create database @1
335544805|-901|42000|Database dialect @1 is not a valid dialect.
335544806|-901|00000|Valid database dialects are @1.
335544807|300|00000|SQL warning code = @1
335544808|301|HY000|DATE data type is now called TIMESTAMP
335544809|-902|38000|Function @1 is in @2, which is not in a permitted directory for external functions.
335544810|-833|22008|value exceeds the range for valid dates
335544811|-901|42000|passed client dialect @1 is not a valid dialect.
335544812|-901|00000|Valid client dialects are @1.
335544813|-904|HY004|Unsupported field type specified in BETWEEN predicate.
335544814|-901|HY000|Services functionality will be supported in a later version  of the product
335544815|-607|00000|GENERATOR @1
335544816|-607|38000|Function @1
335544817|-204|HY000|Invalid parameter to FETCH or FIRST. Only integers >= 0 are allowed.
335544818|-204|42000|Invalid parameter to OFFSET or SKIP. Only integers >= 0 are allowed.
335544819|-902|54000|File exceeded maximum size of 2GB.  Add another database file or use a 64 bit I/O version of Firebird.
335544820|-901|3B000|Unable to find savepoint with name @1 in transaction context
335544821|-104|42000|Invalid column position used in the @1 clause
335544822|-104|42000|Cannot use an aggregate or window function in a WHERE clause, use HAVING (for aggregate only) instead
335544823|-104|42000|Cannot use an aggregate or window function in a GROUP BY clause
335544824|-104|42000|Invalid expression in the @1 (not contained in either an aggregate function or the GROUP BY clause)
335544825|-104|42000|Invalid expression in the @1 (neither an aggregate function nor a part of the GROUP BY clause)
335544826|-104|42000|Nested aggregate and window functions are not allowed
335544827|-904|42000|Invalid argument in EXECUTE STATEMENT - cannot convert to string
335544828|-904|42000|Wrong request type in EXECUTE STATEMENT '@1'
335544829|-904|42000|Variable type (position @1) in EXECUTE STATEMENT '@2' INTO does not match returned column type
335544830|-904|42000|Too many recursion levels of EXECUTE STATEMENT
335544831|-902|28000|Use of @1 at location @2 is not allowed by server configuration
335544832|-904|HY000|Cannot change difference file name while database is in backup mode
335544833|-904|HY000|Physical backup is not allowed while Write-Ahead Log is in use
335544834|-902|24000|Cursor is not open
335544835|-901|08007|Target shutdown mode is invalid for database "@1"
335544836|-802|HY000|Concatenation overflow. Resulting string cannot exceed 32765 bytes in length.
335544837|-204|22011|Invalid offset parameter @1 to SUBSTRING. Only positive integers are allowed.
335544838|-530|42000|Foreign key reference target does not exist
335544839|-530|42000|Foreign key references are present for the record
335544840|-901|HY000|cannot update
335544841|-902|24000|Cursor is already open
335544842|-901|00000|@1
335544843|-901|HY000|Context variable '@1' is not found in namespace '@2'
335544844|-901|HY000|Invalid namespace name '@1' passed to @2
335544845|-901|54000|Too many context variables
335544846|-901|HY000|Invalid argument passed to @1
335544847|-901|42000|BLR syntax error. Identifier @1... is too long
335544848|-836|HY000|exception @1
335544849|-104|22000|Malformed string
335544850|-170|07002|Output parameter mismatch for procedure @1
335544851|-104|42000|Unexpected end of command - line @1, column @2
335544852|-904|42000|partner index segment no @1 has incompatible data type
335544853|-204|22011|Invalid length parameter @1 to SUBSTRING. Negative integers are not allowed.
335544854|-204|2C000|CHARACTER SET @1 is not installed
335544855|-204|22021|COLLATION @1 for CHARACTER SET @2 is not installed
335544856|-902|08003|connection shutdown
335544857|-904|54000|Maximum BLOB size exceeded
335544858|-607|42000|Can't have relation with only computed fields or constraints
335544859|-901|22007|Time precision exceeds allowed range (0-@1)
335544860|-413|HY000|Unsupported conversion to target type BLOB (subtype @1)
335544861|-413|22000|Unsupported conversion to target type ARRAY
335544862|-904|40001|Stream does not support record locking
335544863|-904|42000|Cannot create foreign key constraint @1. Partner index does not exist or is inactive.
335544864|-904|54000|Transactions count exceeded. Perform backup and restore to make database operable again
335544865|-904|42000|Column has been unexpectedly deleted
335544866|-901|HY000|@1 cannot depend on @2
335544867|-204|HY000|Blob sub_types bigger than 1 (text) are for internal use only
335544868|-901|42000|Procedure @1 is not selectable (it does not contain a SUSPEND statement)
335544869|-901|42000|Datatype @1 is not supported for sorting operation
335544870|-901|00000|COLLATION @1
335544871|-901|00000|DOMAIN @1
335544872|-219|42000|domain @1 is not defined
335544873|-171|54000|Array data type can use up to @1 dimensions
335544874|-901|54000|A multi database transaction cannot span more than @1 databases
335544875|0|00000|Bad debug info format
335544876|-901|2F000|Error while parsing procedure @1's BLR
335544877|-901|54000|index key too big
335544878|-904|HY000|concurrent transaction number is @1
335544879|-625|42000|validation error for variable @1, value "@2"
335544880|-625|42000|validation error for @1, value "@2"
335544881|-820|HY000|Difference file name should be set explicitly for database on raw device
335544882|-902|HY000|Login name too long (@1 characters, maximum allowed @2)
335544883|-205|42S22|column @1 is not defined in procedure @2
335544884|-105|42000|Invalid SIMILAR TO pattern
335544885|-901|HY000|Invalid TEB format
335544886|-901|HY000|Found more than one transaction isolation in TPB
335544887|-901|HY000|Table reservation lock type @1 requires table name before in TPB
335544888|-901|HY000|Found more than one @1 specification in TPB
335544889|-901|HY000|Option @1 requires READ COMMITTED isolation in TPB
335544890|-901|HY000|Option @1 is not valid if @2 was used previously in TPB
335544891|-901|HY000|Table name length missing after table reservation @1 in TPB
335544892|-901|HY000|Table name length @1 is too long after table reservation @2 in TPB
335544893|-901|HY000|Table name length @1 without table name after table reservation @2 in TPB
335544894|-901|HY000|Table name length @1 goes beyond the remaining TPB size after table reservation @2
335544895|-901|HY000|Table name length is zero after table reservation @1 in TPB
335544896|-901|HY000|Table or view @1 not defined in system tables after table reservation @2 in TPB
335544897|-901|HY000|Base table or view @1 for view @2 not defined in system tables after table reservation @3 in TPB
335544898|-901|HY000|Option length missing after option @1 in TPB
335544899|-901|HY000|Option length @1 without value after option @2 in TPB
335544900|-901|HY000|Option length @1 goes beyond the remaining TPB size after option @2
335544901|-901|HY000|Option length is zero after table reservation @1 in TPB
335544902|-901|HY000|Option length @1 exceeds the range for option @2 in TPB
335544903|-901|HY000|Option value @1 is invalid for the option @2 in TPB
335544904|-901|HY000|Preserving previous table reservation @1 for table @2, stronger than new @3 in TPB
335544905|-901|HY000|Table reservation @1 for table @2 already specified and is stronger than new @3 in TPB
335544906|-901|HY000|Table reservation reached maximum recursion of @1 when expanding views in TPB
335544907|-901|HY000|Table reservation in TPB cannot be applied to @1 because it's a virtual table
335544908|-901|HY000|Table reservation in TPB cannot be applied to @1 because it's a system table
335544909|-901|HY000|Table reservation @1 or @2 in TPB cannot be applied to @3 because it's a temporary table
335544910|-901|HY000|Cannot set the transaction in read only mode after a table reservation isc_tpb_lock_write in TPB
335544911|-901|HY000|Cannot take a table reservation isc_tpb_lock_write in TPB because the transaction is in read only mode
335544912|-833|22008|value exceeds the range for a valid time
335544913|-833|22008|value exceeds the range for valid timestamps
335544914|-802|22001|string right truncation
335544915|-802|22001|blob truncation when converting to a string: length limit exceeded
335544916|-802|22003|numeric value is out of range
335544917|-901|HYT00|Firebird shutdown is still in progress after the specified timeout
335544918|-901|HY010|Attachment handle is busy
335544919|-901|39000|Bad written UDF detected: pointer returned in FREE_IT function was not allocated by ib_util_malloc
335544920|-901|42000|External Data Source provider '@1' not found
335544921|-901|42000|Execute statement error at @1 : @2Data source : @3
335544922|-901|42000|Execute statement preprocess SQL error
335544923|-901|42000|Statement expected
335544924|-901|42000|Parameter name expected
335544925|-901|42000|Unclosed comment found near '@1'
335544926|-901|42000|Execute statement error at @1 : @2Statement : @3 Data source : @4
335544927|-901|42000|Input parameters mismatch
335544928|-901|42000|Output parameters mismatch
335544929|-901|42000|Input parameter '@1' have no value set
335544930|-104|HY000|BLR stream length @1 exceeds implementation limit @2
335544931|0|HY001|Monitoring table space exhausted
335544932|-172|39000|module name or entrypoint could not be found
335544933|-901|HY018|nothing to cancel
335544934|-901|39000|ib_util library has not been loaded to deallocate memory returned by FREE_IT function
335544935|-904|42000|Cannot have circular dependencies with computed fields
335544936|-902|28000|Security database error
335544937|-833|42000|Invalid data type in DATE/TIME/TIMESTAMP addition or subtraction in add_datettime()
335544938|-833|42000|Only a TIME value can be added to a DATE value
335544939|-833|42000|Only a DATE value can be added to a TIME value
335544940|-833|42000|TIMESTAMP values can be subtracted only from another TIMESTAMP value
335544941|-833|42000|Only one operand can be of type TIMESTAMP
335544942|-833|42000|Only HOUR, MINUTE, SECOND and MILLISECOND can be extracted from TIME values
335544943|-833|42000|HOUR, MINUTE, SECOND and MILLISECOND cannot be extracted from DATE values
335544944|-833|42000|Invalid argument for EXTRACT() not being of DATE/TIME/TIMESTAMP type
335544945|-833|42000|Arguments for @1 must be integral types or NUMERIC/DECIMAL without scale
335544946|-833|42000|First argument for @1 must be integral type or floating point type
335544947|-833|42000|Human readable UUID argument for @1 must be of string type
335544948|-833|42000|Human readable UUID argument for @2 must be of exact length @1
335544949|-833|42000|Human readable UUID argument for @3 must have "-" at position @2 instead of "@1"
335544950|-833|42000|Human readable UUID argument for @3 must have hex digit at position @2 instead of "@1"
335544951|-833|42000|Only HOUR, MINUTE, SECOND and MILLISECOND can be added to TIME values in @1
335544952|-833|42000|Invalid data type in addition of part to DATE/TIME/TIMESTAMP in @1
335544953|-833|42000|Invalid part @1 to be added to a DATE/TIME/TIMESTAMP value in @2
335544954|-833|42000|Expected DATE/TIME/TIMESTAMP type in evlDateAdd() result
335544955|-833|42000|Expected DATE/TIME/TIMESTAMP type as first and second argument to @1
335544956|-833|42000|The result of TIME-<value> in @1 cannot be expressed in YEAR, MONTH, DAY or WEEK
335544957|-833|42000|The result of TIME-TIMESTAMP or TIMESTAMP-TIME in @1 cannot be expressed in HOUR, MINUTE, SECOND or MILLISECOND
335544958|-833|42000|The result of DATE-TIME or TIME-DATE in @1 cannot be expressed in HOUR, MINUTE, SECOND and MILLISECOND
335544959|-833|42000|Invalid part @1 to express the difference between two DATE/TIME/TIMESTAMP values in @2
335544960|-833|42000|Argument for @1 must be positive
335544961|-833|42000|Base for @1 must be positive
335544962|-833|42000|Argument #@1 for @2 must be zero or positive
335544963|-833|42000|Argument #@1 for @2 must be positive
335544964|-833|42000|Base for @1 cannot be zero if exponent is negative
335544965|-833|42000|Base for @1 cannot be negative if exponent is not an integral value
335544966|-833|42000|The numeric scale must be between -128 and 127 in @1
335544967|-833|42000|Argument for @1 must be zero or positive
335544968|-833|42000|Binary UUID argument for @1 must be of string type
335544969|-833|42000|Binary UUID argument for @2 must use @1 bytes
335544970|-902|HY000|Missing required item @1 in service parameter block
335544971|-902|08006|@1 server is shutdown
335544972|-924|08001|Invalid connection string
335544973|-901|HY000|Unrecognized events block
335544974|-902|08004|Could not start first worker thread - shutdown server
335544975|-902|08006|Timeout occurred while waiting for a secondary connection for event processing
335544976|-833|42000|Argument for @1 must be different than zero
335544977|-833|42000|Argument for @1 must be in the range [-1, 1]
335544978|-833|42000|Argument for @1 must be greater or equal than one
335544979|-833|42000|Argument for @1 must be in the range ]-1, 1[
335544980|-104|HY000|Incorrect parameters provided to internal function @1
335544981|-833|42000|Floating point overflow in built-in function @1
335544982|-901|39000|Floating point overflow in result from UDF @1
335544983|-901|39000|Invalid floating point value returned by UDF @1
335544984|-902|42000|Shared memory area is probably already created by another engine instance in another Windows session
335544985|-901|HY000|No free space found in temporary directories
335544986|-901|42000|Explicit transaction control is not allowed
335544987|-902|28000|Use of TRUSTED switches in spb_command_line is prohibited
335544988|-901|42000|PACKAGE @1
335544989|-901|22006|Cannot make field @1 of table @2 NOT NULL because there are NULLs present
335544990|-901|0A000|Feature @1 is not supported anymore
335544991|-901|00000|VIEW @1
335544992|-904|08006|Can not access lock files directory @1
335544993|-901|HY106|Fetch option @1 is invalid for a non-scrollable cursor
335544994|-901|2F000|Error while parsing function @1's BLR
335544995|-901|2F000|Cannot execute function @1 of the unimplemented package @2
335544996|-901|2F000|Cannot execute procedure @1 of the unimplemented package @2
335544997|-901|39000|External function @1 not returned by the external engine plugin @2
335544998|-901|39000|External procedure @1 not returned by the external engine plugin @2
335544999|-901|39000|External trigger @1 not returned by the external engine plugin @2
335545000|-901|39000|Incompatible plugin version @1 for external engine @2
335545001|-901|39000|External engine @1 not found
335545002|-532|08002|Attachment is in use
335545003|-532|25S02|Transaction is in use
335545004|-901|39000|Error loading plugin @1
335545005|-901|00000|Loadable module @1 not found
335545006|-901|00000|Standard plugin entrypoint does not exist in module @1
335545007|-901|00000|Module @1 exists but can not be loaded
335545008|-901|00000|Module @1 does not contain plugin @2 type @3
335545009|-833|42000|Invalid usage of context namespace DDL_TRIGGER
335545010|-901|22002|Value is NULL but isNull parameter was not informed
335545011|-901|2200G|Type @1 is incompatible with BLOB
335545012|-901|22003|Invalid date
335545013|-901|22003|Invalid time
335545014|-901|22003|Invalid timestamp
335545015|-901|22003|Invalid index @1 in function @2
335545016|-836|00000|@1
335545017|-532|HY018|Asynchronous call is already running for this attachment
335545018|-901|42000|Function @1 is private to package @2
335545019|-901|42000|Procedure @1 is private to package @2
335545020|-904|24000|Request can't access new records in relation @1 and should be recompiled
335545021|-901|HY000|invalid events id (handle)
335545022|-104|XX000|Cannot copy statement @1
335545023|-104|22000|Invalid usage of boolean expression
335545024|-833|42000|Arguments for @1 cannot both be zero
335545025|-901|HY000|missing service ID in spb
335545026|-901|42000|External BLR message mismatch: invalid null descriptor at field @1
335545027|-901|42000|External BLR message mismatch: length = @1, expected @2
335545028|-406|42000|Subscript @1 out of bounds [@2, @3]
335545029|-902|28000|Install incomplete. To complete security database initialization please CREATE USER. For details read doc/README.security_database.txt.
335545030|-902|42000|@1 operation is not allowed for system table @2
335545031|-901|2F000|Libtommath error code @1 in function @2
335545032|-902|HY000|unsupported BLR version (expected between @1 and @2, encountered @3)
335545033|-551|28000|expected length @1, actual @2
335545034|-551|28000|Wrong info requested in isc_svc_query() for anonymous service
335545035|-104|HY024|No isc_info_svc_stdin in user request, but service thread requested stdin data
335545036|-551|28000|Start request for anonymous service is impossible
335545037|-104|HY024|All services except for getting server log require switches
335545038|-104|HY109|Size of stdin data is more than was requested from client
335545039|-104|HY024|Crypt plugin @1 failed to load
335545040|-104|22001|Length of crypt plugin name should not exceed @1 bytes
335545041|-901|42818|Crypt failed - already crypting database
335545042|-901|42818|Crypt failed - database is already in requested state
335545043|-902|XX000|Missing crypt plugin, but page appears encrypted
335545044|-902|39000|No providers loaded
335545045|-104|42818|NULL data with non-zero SPB length
335545046|-833|42000|Maximum (@1) number of arguments exceeded for function @2
335545047|-901|42000|External BLR message mismatch: names count = @1, blr count = @2
335545048|-901|42000|External BLR message mismatch: name @1 not found
335545049|-901|26000|Invalid resultset interface
335545050|-804|07000|Message length passed from user application does not match set of columns
335545051|-804|07000|Resultset is missing output format information
335545052|-804|HY021|Message metadata not ready - item @1 is not finished
335545053|-902|XX000|Missing configuration file: @1
335545054|-902|XX000|@1: illegal line <@2>
335545055|-902|XX000|Invalid include operator in @1 for <@2>
335545056|-902|XX000|Include depth too big
335545057|-902|XX000|File to include not found
335545058|-552|28000|Only the owner can change the ownership
335545059|-901|HY000|undefined variable number
335545060|-902|28000|Missing security context for @1
335545061|-902|28000|Missing segment @1 in multisegment connect block parameter
335545062|-902|28000|Different logins in connect and attach packets - client library error
335545063|-902|28000|Exceeded exchange limit during authentication handshake
335545064|-902|28000|Incompatible wire encryption levels requested on client and server
335545065|-902|28000|Client attempted to attach unencrypted but wire encryption is required
335545066|-902|28000|Client attempted to start wire encryption using unknown key @1
335545067|-902|28000|Client attempted to start wire encryption using unsupported plugin @1
335545068|-902|28000|Error getting security database name from configuration file
335545069|-902|28000|Client authentication plugin is missing required data from server
335545070|-902|28000|Client authentication plugin expected @2 bytes of @3 from server, got @1
335545071|-901|HY007|Attempt to get information about an unprepared dynamic SQL statement.
335545072|-901|HY007|Problematic key value is @1
335545073|-901|HY000|Cannot select virtual table @1 for update WITH LOCK
335545074|-901|HY000|Cannot select system table @1 for update WITH LOCK
335545075|-901|HY000|Cannot select temporary table @1 for update WITH LOCK
335545076|-901|42000|System @1 @2 cannot be modified
335545077|-901|08004|Server misconfigured - contact administrator please
335545078|-901|0A000|Deprecated backward compatibility ALTER ROLE ... SET/DROP AUTO ADMIN mapping may be used only for RDB$ADMIN role
335545079|-901|42S01|Mapping @1 already exists
335545080|-901|42S02|Mapping @1 does not exist
335545081|-901|08004|@1 failed when loading mapping cache
335545082|-901|08004|Invalid name <*> in authentication block
335545083|-901|08004|Multiple maps found for @1
335545084|-901|08004|Undefined mapping result - more than one different results found
335545085|-924|HY000|Incompatible mode of attachment to damaged database
335545086|-924|HY000|Attempt to set in database number of buffers which is out of acceptable range [@1:@2]
335545087|-924|HY000|Attempt to temporarily set number of buffers less than @1
335545088|-901|0A000|Global mapping is not available when database @1 is not present
335545089|-901|0A000|Global mapping is not available when table RDB$MAP is not present in database @1
335545090|-901|0P000|Your attachment has no trusted role
335545091|-901|0P000|Role @1 is invalid or unavailable
335545092|-596|HY109|Cursor @1 is not positioned in a valid record
335545093|-901|42702|Duplicated user attribute @1
335545094|-901|42000|There is no privilege for this operation
335545095|-901|42000|Using GRANT OPTION on @1 not allowed
335545096|-904|40001|read conflicts with concurrent update
335545097|-901|08004|@1 failed when working with CREATE DATABASE grants
335545098|-901|0A000|CREATE DATABASE grants check is not possible when database @1 is not present
335545099|-901|0A000|CREATE DATABASE grants check is not possible when table RDB$DB_CREATORS is not present in database @1
335545100|-804|HY000|Interface @3 version too old: expected @1, found @2
335545101|-170|07001|Input parameter mismatch for function @1
335545102|-901|HY000|Error during savepoint backout - transaction invalidated
335545103|-291|42000|Domain used in the PRIMARY KEY constraint of table @1 must be NOT NULL
335545104|-204|2C000|CHARACTER SET @1 cannot be used as a attachment character set
335545105|-901|08004|Some database(s) were shutdown when trying to read mapping data
335545106|-902|08006|Error occurred during login, please check server firebird.log for details
335545107|-902|08006|Database already opened with engine instance, incompatible with current
335545108|-902|08006|Invalid crypt key @1
335545109|-901|XX000|Page requires encryption but crypt plugin is missing
335545110|-904|54000|Maximum index depth (@1 levels) is reached
335545111|-901|0A000|System privilege @1 does not exist
335545112|-902|28000|System privilege @1 is missing
335545113|-902|XX000|Invalid or missing checksum of encrypted database
335545114|-902|28000|You must have SYSDBA rights at this server
335545115|-901|07005|Cannot open cursor for non-SELECT statement
335545116|-104|42000|If <window frame bound 1> specifies @1, then <window frame bound 2> shall not specify @2
335545117|-104|42000|RANGE based window with <expr> {PRECEDING | FOLLOWING} cannot have ORDER BY with more than one value
335545118|-104|42000|RANGE based window with <offset> PRECEDING/FOLLOWING must have a single ORDER BY key of numerical, date, time or timestamp types
335545119|-104|42000|Window RANGE/ROWS PRECEDING/FOLLOWING value must be of a numerical type
335545120|-833|42000|Invalid PRECEDING or FOLLOWING offset in window function: cannot be negative
335545121|-833|42000|Window @1 not found
335545122|-833|42000|Cannot use PARTITION BY clause while overriding the window @1
335545123|-833|42000|Cannot use ORDER BY clause while overriding the window @1 which already has an ORDER BY clause
335545124|-833|42000|Cannot override the window @1 because it has a frame clause. Tip: it can be used without parenthesis in OVER
335545125|-833|42000|Duplicate window definition for @1
335545126|-902|54001|SQL statement is too long. Maximum size is @1 bytes.
335545127|-901|HY008|Config level timeout expired.
335545128|-901|HY008|Attachment level timeout expired.
335545129|-901|HY008|Statement level timeout expired.
335545130|-902|08003|Killed by database administrator.
335545131|-902|08003|Idle timeout expired.
335545132|-902|08003|Database is shutdown.
335545133|-902|08003|Engine is shutdown.
335545134|-902|42000|OVERRIDING clause can be used only when an identity column is present in the INSERT's field list for table/view @1
335545135|-902|42000|OVERRIDING SYSTEM VALUE can be used only for identity column defined as 'GENERATED ALWAYS' in INSERT for table/view @1
335545136|-902|42000|OVERRIDING USER VALUE can be used only for identity column defined as 'GENERATED BY DEFAULT' in INSERT for table/view @1
335545137|-902|42000|OVERRIDING clause should be used when an identity column defined as 'GENERATED ALWAYS' is present in the INSERT's field list for table table/view @1
335545138|-842|HY104|DecFloat precision must be 16 or 34
335545139|-901|22012|Decimal float divide by zero.  The code attempted to divide a DECFLOAT value by zero.
335545140|-901|22000|Decimal float inexact result.  The result of an operation cannot be represented as a decimal fraction.
335545141|-901|22000|Decimal float invalid operation.  An indeterminant error occurred during an operation.
335545142|-901|22003|Decimal float overflow.  The exponent of a result is greater than the magnitude allowed.
335545143|-901|22003|Decimal float underflow.  The exponent of a result is less than the magnitude allowed.
335545144|-901|42000|Sub-function @1 has not been defined
335545145|-901|42000|Sub-procedure @1 has not been defined
335545146|-901|42000|Sub-function @1 has a signature mismatch with its forward declaration
335545147|-901|42000|Sub-procedure @1 has a signature mismatch with its forward declaration
335545148|-901|42000|Default values for parameters are not allowed in definition of the previously declared sub-function @1
335545149|-901|42000|Default values for parameters are not allowed in definition of the previously declared sub-procedure @1
335545150|-901|42000|Sub-function @1 was declared but not implemented
335545151|-901|42000|Sub-procedure @1 was declared but not implemented
335545152|-901|42000|Invalid HASH algorithm @1
335545153|-901|42000|Expression evaluation error for index "@1" on table "@2"
335545154|-901|42000|Invalid decfloat trap state @1
335545155|-901|42000|Invalid decfloat rounding mode @1
335545156|-833|42000|Invalid part @1 to calculate the @1 of a DATE/TIMESTAMP
335545157|-833|42000|Expected DATE/TIMESTAMP value in @1
335545158|-842|HY104|Precision must be from @1 to @2
335545159|-901|HY000|invalid batch handle
335545160|-901|22021|Bad international character in tag @1
335545161|-901|22000|Null data in parameters block with non-zero length
335545162|-901|22000|Items working with running service and getting generic server information should not be mixed in single info block
335545163|-901|22000|Unknown information item, code @1
335545164|-901|22000|Wrong version of blob parameters block @1, should be @2
335545165|-901|28000|User management plugin is missing or failed to load
335545166|-902|XX000|Missing entrypoint @1 in ICU library
335545167|-902|XX000|Could not find acceptable ICU library
335545168|-901|02000|Name @1 not found in system MetadataBuilder
335545169|-901|42000|Parse to tokens error
335545170|-902|08006|Error opening international conversion descriptor from @1 to @2
335545171|-901|07002|Message @1 is out of range, only @2 messages in batch
335545172|-901|07002|Detailed error info for message @1 is missing in batch
335545173|-902|08006|Compression stream init error @1
335545174|-902|08006|Decompression stream init error @1
335545175|-901|22026|Segment size (@1) should not exceed 65535 (64K - 1) when using segmented blob
335545176|-901|22000|Invalid blob policy in the batch for @1() call
335545177|-901|22000|Can't change default BPB after adding any data to batch
335545178|-901|22000|Unexpected info buffer structure querying for server batch parameters
335545179|-901|22000|Duplicated segment @1 in multisegment connect block parameter
335545180|-902|08004|Plugin not supported by network protocol
335545181|-901|22000|Error parsing message format
335545182|-901|22000|Wrong version of batch parameters block @1, should be @2
335545183|-901|54000|Message size (@1) in batch exceeds internal buffer size (@2)
335545184|-901|HY010|Batch already opened for this statement
335545185|-901|07003|Invalid type of statement used in batch
335545186|-901|07001|Statement used in batch must have parameters
335545187|-901|07001|There are no blobs in associated with batch statement
335545188|-901|22000|appendBlobData() is used to append data to last blob but no such blob was added to the batch
335545189|-901|22000|Portions of data, passed as blob stream, should have size multiple to the alignment required for blobs
335545190|-901|22000|Repeated blob id @1 in registerBlob()
335545191|-901|22000|Blob buffer format error
335545192|-901|22000|Unusable (too small) data remained in @1 buffer
335545193|-901|22000|Blob continuation should not contain BPB
335545194|-901|22000|Size of BPB (@1) greater than remaining data (@2)
335545195|-901|22000|Size of segment (@1) greater than current BLOB data (@2)
335545196|-901|22000|Size of segment (@1) greater than available data (@2)
335545197|-901|22000|Unknown blob ID @1 in the batch message
335545198|-901|54000|Internal buffer overflow - batch too big
335545199|-901|54000|Numeric literal too long
335545200|-902|XX000|Error using events in mapping shared memory: @1
335545201|-902|54000|Global mapping memory overflow
335545202|-901|54000|Header page overflow - too many clumplets on it
335545203|-901|28000|No matching client/server authentication plugins configured for execute statement in embedded datasource
335545204|-902|08004|Missing database encryption key for your attachment
335545205|-104|HY024|Key holder plugin @1 failed to load
335545206|-901|01002|Cannot reset user session
335545207|-901|25S02|There are open transactions (@1 active)
335545208|-901|01000|Session was reset with warning(s)
335545209|-901|01102|Transaction is rolled back due to session reset, all changes are lost
335545210|-901|00000|Plugin @1:
335545211|-901|42000|PARAMETER @1
335545212|-901|HY000|Starting page number for file @1 must be @2 or greater
335545213|-901|22009|Invalid time zone offset: @1 - must use format +/-hours:minutes and be between -14:00 and +14:00
335545214|-901|22009|Invalid time zone region: @1
335545215|-901|22009|Invalid time zone ID: @1
335545216|-901|22023|Wrong base64 text length @1, should be multiple of 4
335545217|-901|22023|Invalid first parameter datatype - need string or blob
335545218|-901|22023|Error registering @1 - probably bad tomcrypt library
335545219|-901|22023|Unknown crypt algorithm @1 in USING clause
335545220|-901|22023|Should specify mode parameter for symmetric cipher
335545221|-901|22023|Unknown symmetric crypt mode specified
335545222|-901|22023|Mode parameter makes no sense for chosen cipher
335545223|-901|22023|Should specify initialization vector (IV) for chosen cipher and/or mode
335545224|-901|22023|Initialization vector (IV) makes no sense for chosen cipher and/or mode
335545225|-901|22023|Invalid counter endianess @1
335545226|-901|22023|Counter endianess parameter is not used in mode @1
335545227|-901|22023|Too big counter value @1, maximum @2 can be used
335545228|-901|22023|Counter length/value parameter is not used with @1 @2
335545229|-901|22023|Invalid initialization vector (IV) length @1, need @2
335545230|-901|22000|TomCrypt library error: @1
335545231|-901|22023|Starting PRNG yarrow
335545232|-901|22023|Setting up PRNG yarrow
335545233|-901|22023|Initializing @1 mode
335545234|-901|22023|Encrypting in @1 mode
335545235|-901|22023|Decrypting in @1 mode
335545236|-901|22023|Initializing cipher @1
335545237|-901|22023|Encrypting using cipher @1
335545238|-901|22023|Decrypting using cipher @1
335545239|-901|22023|Setting initialization vector (IV) for @1
335545240|-901|22023|Invalid initialization vector (IV) length @1, need  8 or 12
335545241|-901|22023|Encoding @1
335545242|-901|22023|Decoding @1
335545243|-901|22023|Importing RSA key
335545244|-901|22023|Invalid OAEP packet
335545245|-901|22023|Unknown hash algorithm @1
335545246|-901|22023|Making RSA key
335545247|-901|22023|Exporting @1 RSA key
335545248|-901|22023|RSA-signing data
335545249|-901|22023|Verifying RSA-signed data
335545250|-901|22023|Invalid key length @1, need 16 or 32
335545251|-901|08003|invalid replicator handle
335545252|-901|0B000|Transaction's base snapshot number does not exist
335545253|-901|42000|Input parameter '@1' is not used in SQL query text
335545254|-551|28000|Effective user is @1
335545255|-901|42000|Invalid time zone bind mode @1
335545256|-901|42000|Invalid decfloat bind mode @1
335545257|-901|22023|Invalid hex text length @1, should be multiple of 2
335545258|-901|22023|Invalid hex digit @1 at position @2
335545259|-902|08004|Error processing isc_dpb_set_bind clumplet "@1"
335545260|-902|08004|The following statement failed: @1
335545261|-901|22000|Can not convert @1 to @2
335545262|-402|42000|cannot update old BLOB
335545263|-402|42000|cannot read from new BLOB
335545264|-901|42000|No permission for CREATE @1 operation
335545265|-901|42000|SUSPEND could not be used without RETURNS clause in PROCEDURE or EXECUTE BLOCK
335545266|304|01004|String truncated warning due to the following reason
335545267|304|01004|Monitoring data does not fit into the field
335545268|304|01004|Engine data does not fit into return value of system function
335545269|-811|21000|Multiple source records cannot match the same target during MERGE
335545270|-902|XX000|RDB$PAGES written by non-system transaction, DB appears to be damaged
335545271|-902|HY000|Replication error
335545272|-902|08003|Reset of user session failed. Connection is shut down.
335545273|-902|XX000|File size is less than expected
335545274|-901|22023|Invalid key length @1, need >@2
335545275|-901|HY000|Invalid information arguments
335545276|-901|22023|Empty or NULL parameter @1 is not accepted
335545277|-901|HY000|Undefined local table number @1
335545278|-901|22024|Invalid text <@1> after quoted string
335545279|-901|22024|Missing terminating quote <@1> in the end of quoted string
335545280|-902|08006|@1: inconsistent shared memory type/version; found @2, expected @3
335545281|-902|08006|@1-bit engine can't open database already opened by @2-bit engine
335545282|-281|HY000|Procedures cannot specify access type other than NATURAL in the plan
335545283|-402|42000|Invalid RDB$BLOB_UTIL handle
335545284|-402|42000|Invalid temporary BLOB ID
335545285|-901|HY000|ODS upgrade failed while adding new system %s
335545286|-924|HY000|Wrong parallel workers value @1, valid range are from 1 to @2
335545287|-902|42000|Definition of index expression is not found for index @1
335545288|-902|42000|Definition of index condition is not found for index @1
335545289|-625|42000|Variable @1 is not initialized
335545290|-170|07001|Parameter @1 does not exist
335545291|-170|07001|Parameter @1 has no default value and was not specified or was specified with DEFAULT
335545292|-170|07001|Parameter @1 has multiple assignments
335545293|-901|HY000|Cannot recognize "@1" part of date format
335545294|-901|HY000|Cannot find closing " for raw text in date format
335545295|-901|HY000|It is not possible to use this data type for date formatting
335545296|-901|HY000|Cannot use "@1" format with current date type
335545297|-901|HY000|Value for @1 pattern is out of range [@2, @3]
335545298|-901|HY000|@1 is not MONTH
335545299|-901|HY000|@1 is incorrect period for 12H, it should be A.M. or P.M.
335545300|-901|HY000|All data has been read, but format pattern wants more. Unfilled patterns: "@1"
335545301|-901|HY000|There is a trailing part of input string that does not fit into FORMAT: "@1"
335545302|-901|HY000|@1 can't be used without @2
335545303|-901|HY000|@1 can't be used without @2 and vice versa
335545304|-901|HY000|@1 incompatible with @2
335545305|-901|HY000|Can use only one of these patterns @1
335545306|-901|HY000|Cannot use the same pattern twice: @1
335545307|-833|42000|Invalid GEN_UUID version (@1). Must be 4 or 7
335545308|-901|42000|Unable to run sweep
335545309|-901|42000|Another instance of sweep is already running
335545310|-901|42000|Database in read only state
335545311|-901|42000|Attachment has no cleanup flag set
335545312|-901|HY000|Invalid time zone region or displacement: @1
335545313|-833|42000|Arguments for range-based FOR must be exact numeric types
335545314|-833|42000|Range-based FOR BY argument must be positive
335545315|-901|HY000|Cannot find value in input string for "@1" pattern
335545316|-901|HY000|Invalid name: @1
335545317|-901|HY000|Invalid list of unqualified names: @1
335545318|-901|HY000|User attachments are not allowed for the database being restored
335545319|-833|42000|Argument STEP must be different than zero for function @1
335545320|-833|42000|Arguments for @1 function must be exact numeric types
335545321|-833|42000|Argument for @1 must be in the range [0, 1]
335545322|-833|42000|Argument for @1 function must be numeric types
335545323|-833|42000|The PERCENTILE_DISC and PERENTILE_CONT functions support only one sort item in WITHIN GROUP
335545324|-833|42000|Argument for @1 function must be constant within each group
335545325|-901|27000|UPDATE will overwrite changes made by the trigger or by the another UPDATE in the same cursor
335545326|-901|00000|Plugin @1 can not be loaded - name should not contain directory separator and path component
335545327|-901|42000|The constant @1 is private
335545328|-901|42000|Use an alias to resolve the conflict
335545329|-901|2F000|Error while parsing BLR value of the constant @1
335545330|-901|2F000|Error while reading type of the constant with name @1
335545331|-901|2F000|Constant @1 cannot be found
335545332|-901|2F000|@1 is not supported to be a constant type
335545333|-901|42000|The constant @1 is not defined
335545334|-901|42000|CONSTANT @1
335545335|-901|42000|Table @1 is private to package @2
335545336|-901|HY000|Invalid position to read/write in a temporary file (positon: @1, size: @2)
335545337|-104|42000|Aggregate function @1 cannot be used in non-aggregate context
335545338|-204|42000|Aggregate function input parameters may be referenced only in ON ACCUMULATE DO
335545339|-204|42000|EXIT is not allowed in ON GROUP DO section of aggregate function
335545340|-204|42000|RETURN is not allowed in ON START DO, ON ACCUMULATE DO or ON FINISH DO sections of aggregate function; use EXIT instead
335545341|-833|42000|Number of arguments of hypothetical-set aggregate function @1 must match number of sort items in WITHIN GROUP clause
335545342|-804|07000|Statement format outdated, need to be reprepared
335545343|-901|0A000|Running under user savepoint @1, DDL prohibited
335545344|-902|08001|Tablespace file "@1" already exists
335545345|-901|42000|TABLESPACE @1
335545346|-902|08001|Tablespace file "@1" does not exist
335545347|-902|08001|Tablespace file "@1" is already used by tablespace @2
335545348|-901|54001|The statement is too deeply nested
335545349|-901|54000|FORMAT string is too long
335545350|-901|24000|Cursor @1 cannot be used while it is being opened or fetched
335740929|-901|00000|data base file name (@1) already given
335740930|-901|00000|invalid switch @1
335740931|||gfix version @1
335740932|-901|00000|incompatible switch combination
335740933|-901|00000|replay log pathname required
335740934|-901|00000|number of page buffers for cache required
335740935|-901|00000|numeric value required
335740936|-901|00000|positive numeric value required
335740937|-901|00000|number of transactions per sweep required
335740938|||transaction number or "all" required
335740939|||"sync" or "async" required
335740940|-901|00000|"full" or "reserve" required
335740941|-901|00000|user name required
335740942|-901|00000|password required
335740943|-901|00000|subsystem name
335740944|-901|00000|"wal" required
335740945|-901|00000|number of seconds required
335740946|-901|00000|numeric value between 0 and 32767 inclusive required
335740947|-901|00000|must specify type of shutdown
335740948|-901|00000|please retry, specifying an option
335740949|||plausible options are:
335740950|||\n    Options can be abbreviated to the unparenthesized characters
335740951|-901|00000|please retry, giving a database name
335740952|||Summary of validation errors
335740953|||   -ac(tivate_shadow)   activate shadow file for database usage
335740954|||   -at(tach)            shutdown new database attachments
335740955|||	-begin_log	begin logging for replay utility
335740956|||   -b(uffers)           set page buffers <n>
335740957|||   -co(mmit)            commit transaction <tr / all>
335740958|||   -ca(che)             shutdown cache manager
335740959|||	-disable	disable WAL
335740960|||   -fu(ll)              validate record fragments (-v)
335740961|||   -fo(rce_shutdown)    force database shutdown
335740962|||   -h(ousekeeping)      set sweep interval <n>
335740963|||   -i(gnore)            ignore checksum errors
335740964|||   -k(ill_shadow)       kill all unavailable shadow files
335740965|||   -l(ist)              show limbo transactions
335740966|||   -me(nd)              prepare corrupt database for backup
335740967|||   -n(o_update)         read-only validation (-v)
335740968|||   -o(nline)            database online <single / multi / normal>
335740969|||   -pr(ompt)            prompt for commit/rollback (-l)
335740970|||   -pa(ssword)          default password
335740971|||	-quit_log	quit logging for replay utility
335740972|||   -r(ollback)          rollback transaction <tr / all>
335740973|||   -sw(eep)             force garbage collection
335740974|||   -sh(utdown)          shutdown <full / single / multi>
335740975|||   -tw(o_phase)         perform automated two-phase recovery
335740976|||   -tra(nsaction)       shutdown transaction startup
335740977|||   -u(se)               use full or reserve space for versions
335740978|||   -user                default user name
335740979|||   -v(alidate)          validate database structure
335740980|||   -w(rite)             write synchronously or asynchronously
335740981|||   -x                   set debug on
335740982|||   -z                   print software version number
335740983|||\n	Number of record level errors	: @1
335740984|||	Number of Blob page errors	: @1
335740985|||	Number of data page errors	: @1
335740986|||	Number of index page errors	: @1
335740987|||	Number of pointer page errors	: @1
335740988|||	Number of transaction page errors	: @1
335740989|||	Number of database page errors	: @1
335740990|||bad block type
335740991|-901|00000|internal block exceeds maximum size
335740992|-901|00000|corrupt pool
335740993|-901|00000|virtual memory exhausted
335740994|-901|00000|bad pool id
335740995|-901|00000|Transaction state @1 not in valid range.
335740996|||ATTACH_DATABASE: attempted attach of @1,
335740997||| failed
335740998||| succeeded
335740999|||Transaction @1 is in limbo.
335741000|||More limbo transactions than fit.  Try again
335741001|||Unrecognized info item @1
335741002|||A commit of transaction @1 will violate two-phase commit.
335741003|||A rollback of transaction @1 is needed to preserve two-phase commit.
335741004|||Transaction @1 has already been partially committed.
335741005|||A rollback of this transaction will violate two-phase commit.
335741006|||Transaction @1 has been partially committed.
335741007|||A commit is necessary to preserve the two-phase commit.
335741008|||Insufficient information is available to determine
335741009|||a proper action for transaction @1.
335741010|||Transaction @1: All subtransactions have been prepared.
335741011|||Either commit or rollback is possible.
335741012|-901|00000|unexpected end of input
335741013|||Commit, rollback, or neither (c, r, or n)?
335741014|||Could not reattach to database for transaction @1.
335741015|||Original path: @1
335741016|||Enter a valid path:
335741017|||Attach unsuccessful.
335741018|-901|00000|failed to reconnect to a transaction in database @1
335741019|||Transaction @1:
335741020|||  Multidatabase transaction:
335741021|||    Host Site: @1
335741022|||    Transaction @1
335741023|||has been prepared.
335741024|||has been committed.
335741025|||has been rolled back.
335741026|||is not available.
335741027|||is not found, assumed not prepared.
335741028|||is not found, assumed to be committed.
335741029|||        Remote Site: @1
335741030|||        Database Path: @1
335741031|||  Automated recovery would commit this transaction.
335741032|||  Automated recovery would rollback this transaction.
335741033|||Warning: Multidatabase transaction is in inconsistent state for recovery.
335741034|||Transaction @1 was committed, but prior ones were rolled back.
335741035|||Transaction @1 was rolled back, but prior ones were committed.
335741036|-901|00000|Transaction description item unknown
335741037|||   -mo(de)              read_only or read_write database
335741038|-901|00000|"read_only" or "read_write" required
335741039|||   -sq(l_dialect)       set database dialect n
335741040|||database SQL dialect must be one of '@1'
335741041|||dialect number required
335741042|-901|00000|positive or zero numeric value required
335741043|||   -tru(sted)           use trusted authentication
335741044|||could not open password file @1, errno @2
335741045|||could not read password file @1, errno @2
335741046|||empty password file @1
335741047|||   -fe(tch_password)    fetch password from file
335741048|||usage: gfix [options] <database>
335741049|||   -nol(inger)          close database ignoring linger setting for it
335741050|||	Number of inventory page errors	: @1
335741051|||	Number of record level warnings	: @1
335741052|||	Number of blob page warnings	: @1
335741053|||	Number of data page warnings	: @1
335741054|||	Number of index page warnings	: @1
335741055|||	Number of pointer page warnings	: @1
335741056|||	Number of transaction page warnings	: @1
335741057|||	Number of database page warnings	: @1
335741058|||	Number of inventory page warnings	: @1
335741059|||   -icu                 fix database to be usable with present ICU version
335741060|||   -role                set SQL role name
335741061|||SQL role name required
335741062|||   -repl(ica)           replica mode <none / read_only / read_write>
335741063|||replica mode (none / read_only / read_write) required
335741064|||   -par(allel)          parallel workers <n> (-sweep, -icu)
335741065|||   -up(grade)           upgrade database ODS
336003074|-607|HY000|Cannot SELECT RDB$DB_KEY from a stored procedure.
336003075|-104|HY000|Precision 10 to 18 changed from DOUBLE PRECISION in SQL dialect 1 to 64-bit scaled integer in SQL dialect 3
336003076|301|01000|Use of @1 expression that returns different results in dialect 1 and dialect 3
336003077|-104|HY000|Database SQL dialect @1 does not support reference to @2 datatype
336003079|-817|HY000|DB dialect @1 and client dialect @2 conflict with respect to numeric precision @3.
336003080|301|HY104|WARNING: Numeric literal @1 is interpreted as a floating-point
336003081|301|HY104|value in SQL dialect 1, but as an exact numeric value in SQL dialect 3.
336003082|301|HY104|WARNING: NUMERIC and DECIMAL fields with precision 10 or greater are stored
336003083|301|HY104|as approximate floating-point values in SQL dialect 1, but as 64-bit
336003084|301|HY104|integers in SQL dialect 3.
336003085|-204|42702|Ambiguous field name between @1 and @2
336003086|-607|38000|External function should have return position between 1 and @1
336003087|-104|HY000|Label @1 @2 in the current scope
336003088|-104|HY004|Datatypes @1are not comparable in expression @2
336003089|-504|24000|Empty cursor name is not allowed
336003090|-502|24000|Statement already has a cursor @1 assigned
336003091|-502|34000|Cursor @1 is not found in the current context
336003092|-502|24000|Cursor @1 already exists in the current context
336003093|-502|34000|Relation @1 is ambiguous in cursor @2
336003094|-502|34000|Relation @1 is not found in cursor @2
336003095|-504|24000|Cursor is not open
336003096|-607|HY004|Data type @1 is not supported for EXTERNAL TABLES. Relation '@2', field '@3'
336003097|-804|0A000|Feature not supported on ODS version older than @1.@2
336003098|-660|22000|Primary key required on table @1
336003099|-313|42000|UPDATE OR INSERT field list does not match primary key of table @1
336003100|-313|42000|UPDATE OR INSERT field list does not match MATCHING clause
336003101|-817|54001|UPDATE OR INSERT without MATCHING could not be used with views based on more than one table
336003102|-817|42000|Incompatible trigger type
336003103|-817|42000|Database trigger type can't be changed
336003104|-607|HY000|To be used with RDB$RECORD_VERSION, @1 must be a table or a view of single table
336003105|-802|07002|SQLDA version expected between @1 and @2, found @3
336003106|-802|07002|at SQLVAR index @1
336003107|-802|07002|empty pointer to NULL indicator variable
336003108|-802|07002|empty pointer to data
336003109|-802|07002|No SQLDA for input values provided
336003110|-802|07002|No SQLDA for output values provided
336003111|-313|07001|Wrong number of parameters (expected @1, got @2)
336003112|-817|42000|Invalid DROP SQL SECURITY clause
336003113|-313|42000|UPDATE OR INSERT value for field @1, part of the implicit or explicit MATCHING clause, cannot be DEFAULT
336003114|-607|42000|LOCAL TEMPORARY TABLE @1 cannot be referenced in @2
336003115|-104|42000|USING statement must contain at least one clause
336003116|-104|42000|Named and positional parameters cannot be mixed
336003117|-804|HY004|Cannot determine the data type of parameter @1
336003118|-104|42000|Named parameter @1 cannot be used more than once as CALL output argument or also as input
336003119|-104|42000|Unreachable WHEN @1 clause specified after unconditional WHEN @1 clause in MERGE
336068609|||ODS version not supported by DYN
336068610|||unsupported DYN verb
336068611|||STORE RDB$FIELD_DIMENSIONS failed
336068612|||unsupported DYN verb
336068613|||@1
336068614|||unsupported DYN verb
336068615|||DEFINE BLOB FILTER failed
336068616|||DEFINE GENERATOR failed
336068617|||DEFINE GENERATOR unexpected DYN verb
336068618|||DEFINE FUNCTION failed
336068619|||unsupported DYN verb
336068620|||DEFINE FUNCTION ARGUMENT failed
336068621|||STORE RDB$FIELDS failed
336068622|||No table specified for index
336068623|||STORE RDB$INDEX_SEGMENTS failed
336068624|||unsupported DYN verb
336068625|||PRIMARY KEY column lookup failed
336068626|||could not find UNIQUE or PRIMARY KEY constraint in table @1 with specified columns
336068627|||PRIMARY KEY lookup failed
336068628|||could not find PRIMARY KEY index in specified table @1
336068629|||STORE RDB$INDICES failed
336068630|||STORE RDB$FIELDS failed
336068631|||STORE RDB$RELATION_FIELDS failed
336068632|||STORE RDB$RELATIONS failed
336068633|||STORE RDB$USER_PRIVILEGES failed defining a table
336068634|||unsupported DYN verb
336068635|||STORE RDB$RELATIONS failed
336068636|||STORE RDB$FIELDS failed
336068637|||STORE RDB$RELATION_FIELDS failed
336068638|||unsupported DYN verb
336068639|||DEFINE TRIGGER failed
336068640|||unsupported DYN verb
336068641|||DEFINE TRIGGER MESSAGE failed
336068642|||STORE RDB$VIEW_RELATIONS failed
336068643|||ERASE RDB$FIELDS failed
336068644|||ERASE BLOB FILTER failed
336068645|-901|42000|BLOB Filter @1 not found
336068646|||unsupported DYN verb
336068647|||ERASE RDB$FUNCTION_ARGUMENTS failed
336068648|||ERASE RDB$FUNCTIONS failed
336068649|-901|42000|Function @1 not found
336068650|||unsupported DYN verb
336068651|||Domain @1 is used in table @2 (local name @3) and cannot be dropped
336068652|||ERASE RDB$FIELDS failed
336068653|||ERASE RDB$FIELDS failed
336068654|||Column not found
336068655|||ERASE RDB$INDICES failed
336068656|-901|42000|Index not found
336068657|||ERASE RDB$INDEX_SEGMENTS failed
336068658|||No segments found for index
336068659|||No table specified in ERASE RFR
336068660|||Column @1 from table @2 is referenced in view @3
336068661|||ERASE RDB$RELATION_FIELDS failed
336068662|-901|42000|View @1 not found
336068663|||Column not found for table
336068664|||ERASE RDB$INDEX_SEGMENTS failed
336068665|||ERASE RDB$INDICES failed
336068666|||ERASE RDB$RELATION_FIELDS failed
336068667|||ERASE RDB$VIEW_RELATIONS failed
336068668|||ERASE RDB$RELATIONS failed
336068669|||Table not found
336068670|||ERASE RDB$USER_PRIVILEGES failed
336068671|||ERASE RDB$FILES failed
336068672|||unsupported DYN verb
336068673|||ERASE RDB$TRIGGER_MESSAGES failed
336068674|||ERASE RDB$TRIGGERS failed
336068675|||Trigger not found
336068676|||MODIFY RDB$VIEW_RELATIONS failed
336068677|||unsupported DYN verb
336068678|||TRIGGER NAME expected
336068679|||ERASE TRIGGER MESSAGE failed
336068680|||Trigger Message not found
336068681|||unsupported DYN verb
336068682|||ERASE RDB$SECURITY_CLASSES failed
336068683|||Security class not found
336068684|||unsupported DYN verb
336068685|||SELECT RDB$USER_PRIVILEGES failed in grant
336068686|||SELECT RDB$USER_PRIVILEGES failed in grant
336068687|||STORE RDB$USER_PRIVILEGES failed in grant
336068688|||Specified domain or source column does not exist
336068689|||Generation of column name failed
336068690|||Generation of index name failed
336068691|||Generation of trigger name failed
336068692|||MODIFY DATABASE failed
336068693|||MODIFY RDB$CHARACTER_SETS failed
336068694|||MODIFY RDB$COLLATIONS failed
336068695|||MODIFY RDB$FIELDS failed
336068696|||MODIFY RDB$BLOB_FILTERS failed
336068697|-901|42000|Domain not found
336068698|||unsupported DYN verb
336068699|||MODIFY RDB$INDICES failed
336068700|||MODIFY RDB$FUNCTIONS failed
336068701|||Index column not found
336068702|||MODIFY RDB$GENERATORS failed
336068703|||MODIFY RDB$RELATION_FIELDS failed
336068704|||Local column @1 not found
336068705|||add EXTERNAL FILE not allowed
336068706|||drop EXTERNAL FILE not allowed
336068707|||MODIFY RDB$RELATIONS failed
336068708|||MODIFY RDB$PROCEDURE_PARAMETERS failed
336068709|||Table column not found
336068710|||MODIFY TRIGGER failed
336068711|||TRIGGER NAME expected
336068712|||unsupported DYN verb
336068713|||MODIFY TRIGGER MESSAGE failed
336068714|||Create metadata BLOB failed
336068715|||Write metadata BLOB failed
336068716|||Close metadata BLOB failed
336068717|-901|42000|Triggers created automatically cannot be modified
336068718|||unsupported DYN verb
336068719|||ERASE RDB$USER_PRIVILEGES failed in revoke(1)
336068720|||Access to RDB$USER_PRIVILEGES failed in revoke(2)
336068721|||ERASE RDB$USER_PRIVILEGES failed in revoke (3)
336068722|||Access to RDB$USER_PRIVILEGES failed in revoke (4)
336068723|||CREATE VIEW failed
336068724||| attempt to index BLOB column in INDEX @1
336068725||| attempt to index array column in index @1
336068726|||key size too big for index @1
336068727|||no keys for index @1
336068728|||Unknown columns in index @1
336068729|||STORE RDB$RELATION_CONSTRAINTS failed
336068730|||STORE RDB$CHECK_CONSTRAINTS failed
336068731|||Column: @1 not defined as NOT NULL - cannot be used in PRIMARY KEY constraint definition
336068732|||A column name is repeated in the definition of constraint: @1
336068733|||Integrity Constraint lookup failed
336068734|||Same set of columns cannot be used in more than one PRIMARY KEY and/or UNIQUE constraint definition
336068735|||STORE RDB$REF_CONSTRAINTS failed
336068736|||No table specified in delete_constraint
336068737|||ERASE RDB$RELATION_CONSTRAINTS failed
336068738|||CONSTRAINT @1 does not exist.
336068739|||Generation of constraint name failed
336068740|-901|42S01|Table @1 already exists
336068741|||Number of referencing columns do not equal number of referenced columns
336068742|||STORE RDB$PROCEDURES failed
336068743|||Procedure @1 already exists
336068744|||STORE RDB$PROCEDURE_PARAMETERS failed
336068745|||Store into system table @1 failed
336068746|||ERASE RDB$PROCEDURE_PARAMETERS failed
336068747|||ERASE RDB$PROCEDURES failed
336068748|-901|42000|Procedure @1 not found
336068749|||MODIFY RDB$PROCEDURES failed
336068750|||DEFINE EXCEPTION failed
336068751|||ERASE EXCEPTION failed
336068752|-901|42000|Exception not found
336068753|||MODIFY EXCEPTION failed
336068754|-901|42000|Parameter @1 in procedure @2 not found
336068755|-901|42000|Trigger @1 not found
336068756|||Only one data type change to the domain @1 allowed at a time
336068757|||Only one data type change to the field @1 allowed at a time
336068758|||STORE RDB$FILES failed
336068759|-901|42000|Character set @1 not found
336068760|-901|42000|Collation @1 not found
336068761|||ERASE RDB$LOG_FILES failed
336068762|||STORE RDB$LOG_FILES failed
336068763|-901|42000|Role @1 not found
336068764|||Difference file lookup failed
336068765|||DEFINE SHADOW failed
336068766|||MODIFY RDB$ROLES failed
336068767|-901|42000|Name longer than database column size
336068768|||"Only one constraint allowed for a domain"
336068770|||Looking up column position failed
336068771|||A node name is not permitted in a table with external file definition
336068772|||Shadow lookup failed
336068773|||Shadow @1 already exists
336068774|||Cannot add file with the same name as the database or added files
336068775|||no grant option for privilege @1 on column @2 of table/view @3
336068776|||no grant option for privilege @1 on column @2 of base table/view @3
336068777|||no grant option for privilege @1 on table/view @2 (for column @3)
336068778|||no grant option for privilege @1 on base table/view @2 (for column @3)
336068779|||no @1 privilege with grant option on table/view @2 (for column @3)
336068780|||no @1 privilege with grant option on base table/view @2 (for column @3)
336068781|||no grant option for privilege @1 on table/view @2
336068782|||no @1 privilege with grant option on table/view @2
336068783|||table/view @1 does not exist
336068784|-901|42S22|column @1 does not exist in table/view @2
336068785|||Can not alter a view
336068786|||EXTERNAL FILE table not supported in this context
336068787|||attempt to index COMPUTED BY column in INDEX @1
336068788|||Table Name lookup failed
336068789|||attempt to index a view
336068790|||SELECT RDB$RELATIONS failed in grant
336068791|||SELECT RDB$RELATION_FIELDS failed in grant
336068792|||SELECT RDB$RELATIONS/RDB$OWNER_NAME failed in grant
336068793|||SELECT RDB$USER_PRIVILEGES failed in grant
336068794|||SELECT RDB$VIEW_RELATIONS/RDB$RELATION_FIELDS/... failed in grant
336068795|||column @1 from table @2 is referenced in index @3
336068796|-901|28000|SQL role @1 does not exist
336068797|-901|28000|user @1 has no grant admin option on SQL role @2
336068798|-901|28000|user @1 is not a member of SQL role @2
336068799|-901|28000|@1 is not the owner of SQL role @2
336068800|-901|28000|@1 is a SQL role and not a user
336068801|-901|28000|user name @1 could not be used for SQL role
336068802|-901|42000|SQL role @1 already exists
336068803|-901|28000|keyword @1 can not be used as a SQL role name
336068804|-901|28000|SQL roles are not supported in on older versions of the database.  A backup and restore of the database is required.
336068812|-612|42000|Cannot rename domain @1 to @2.  A domain with that name already exists.
336068813|-612|42S21|Cannot rename column @1 to @2.  A column with that name already exists in table @3.
336068814|-383|42000|Column @1 from table @2 is referenced in @3
336068815|-315|42000|Cannot change datatype for column @1.  Changing datatype is not supported for BLOB or ARRAY columns.
336068816|-829|42000|New size specified for column @1 must be at least @2 characters.
336068817|-829|42000|Cannot change datatype for @1.  Conversion from base type @2 to @3 is not supported.
336068818|-829|42000|Cannot change datatype for column @1 from a character type to a non-character type.
336068819|||unable to allocate memory from the operating system
336068820|-901|42000|Zero length identifiers are not allowed
336068821|||ERASE RDB$GENERATORS failed
336068822|-901|42000|Sequence @1 not found
336068823|||Difference file is not defined
336068824|||Difference file is already defined
336068825|||Database is already in the physical backup mode
336068826|||Database is not in the physical backup mode
336068827|||DEFINE COLLATION failed
336068828|||CREATE COLLATION statement is not supported in older versions of the database.  A backup and restore is required.
336068829|-829|2C000|Maximum number of collations per character set exceeded
336068830|-829|HY000|Invalid collation attributes
336068831|||Collation @1 not installed for character set @2
336068832|||Cannot use the internal domain @1 as new type for field @2
336068833|||Default value is not allowed for array type in field @1
336068834|||Default value is not allowed for array type in domain @1
336068835|||DYN_UTIL_is_array failed for domain @1
336068836|||DYN_UTIL_copy_domain failed for domain @1
336068837|||Local column @1 doesn't have a default
336068838|||Local column @1 default belongs to domain @2
336068839|||File name is invalid
336068840|-901|HY000|@1 cannot reference @2
336068841|||Local column @1 is computed, cannot set a default value
336068842|||ERASE RDB$COLLATIONS failed
336068843|-901|HY000|Collation @1 is used in table @2 (field name @3) and cannot be dropped
336068844|-901|HY000|Collation @1 is used in domain @2 and cannot be dropped
336068845|-607|HY000|Cannot delete system collation
336068846|-901|HY000|Cannot delete default collation of CHARACTER SET @1
336068847|||Domain @1 is used in procedure @2 (parameter name @3) and cannot be dropped
336068848|||Field @1 cannot be used twice in index @2
336068849|-901|42000|Table @1 not found
336068850|||attempt to reference a view (@1) in a foreign key
336068851|-901|HY000|Collation @1 is used in procedure @2 (parameter name @3) and cannot be dropped
336068852|-829|42000|New scale specified for column @1 must be at most @2.
336068853|-829|42000|New precision specified for column @1 must be at least @2.
336068854|||@1 is not grantor of @2 on @3 to @4.
336068855|106|42000|Warning: @1 on @2 is not granted to @3.
336068856|-901|0A000|Feature '@1' is not supported in ODS @2.@3
336068857|-829|42000|Cannot add or remove COMPUTED from column @1
336068858|-901|42000|Password should not be empty string
336068859|-901|42S11|Index @1 already exists
336068860|||Only @1 or user with privilege USE_GRANTED_BY_CLAUSE can use GRANTED BY clause
336068861|||Exception @1 already exists
336068862|||Sequence @1 already exists
336068863|||ERASE RDB$USER_PRIVILEGES failed in REVOKE ALL ON ALL
336068864|-901|42000|Package @1 not found
336068865|-901|42000|Schema @1 not found
336068866|-607|HY000|Cannot ALTER or DROP system procedure @1
336068867|-607|HY000|Cannot ALTER or DROP system trigger @1
336068868|-607|HY000|Cannot ALTER or DROP system function @1
336068869|-607|HY000|Invalid DDL statement for procedure @1
336068870|-607|HY000|Invalid DDL statement for trigger @1
336068871|-901|42000|Function @1 has not been defined on the package body @2
336068872|-901|42000|Procedure @1 has not been defined on the package body @2
336068873|-901|42000|Function @1 has a signature mismatch on package body @2
336068874|-901|42000|Procedure @1 has a signature mismatch on package body @2
336068875|-901|42000|Default values for parameters are not allowed in the definition of a previously declared packaged procedure @1.@2
336068876|||Function @1 already exists
336068877|-901|42000|Package body @1 already exists
336068878|-607|HY000|Invalid DDL statement for function @1
336068879|-901|42000|Cannot alter new style function @1 with ALTER EXTERNAL FUNCTION. Use ALTER FUNCTION instead.
336068880|||Cannot delete system generator @1
336068881|||Identity column @1 of table @2 must be of exact number type with zero scale
336068882|||Identity column @1 of table @2 cannot be changed to NULLable
336068883|||Identity column @1 of table @2 cannot have default value
336068884|||Domain @1 must be of exact number type with zero scale because it's used in an identity column
336068885|||Generation of generator name failed
336068886|-901|42000|Parameter @1 in function @2 not found
336068887|-901|42000|Parameter @1 of routine @2 not found
336068888|-901|42000|Parameter @1 of routine @2 is ambiguous (found in both procedures and functions). Use a specifier keyword.
336068889|-901|HY000|Collation @1 is used in function @2 (parameter name @3) and cannot be dropped
336068890|-901|HY000|Domain @1 is used in function @2 (parameter name @3) and cannot be dropped
336068891|-901|42000|ALTER USER requires at least one clause to be specified
336068892|||Cannot delete system SQL role @1
336068893|||Column @1 is not an identity column
336068894|-901|42000|Duplicate @1 @2
336068895|-901|42000|System @1 @2 cannot be modified
336068896|-901|42000|INCREMENT BY 0 is an illegal option for sequence @1
336068897|-901|42000|Can't use @1 in FOREIGN KEY constraint
336068898|-901|42000|Default values for parameters are not allowed in the definition of a previously declared packaged function @1.@2
336068899|||Password must be specified when creating user
336068900|-901|42000|role @1 can not be granted to role @2
336068901|||DROP SYSTEM PRIVILEGES should not be used in CREATE ROLE operator
336068902|||Access to SYSTEM PRIVILEGES in ROLES denied to @1
336068903|||Only @1, DB owner @2 or user with privilege USE_GRANTED_BY_CLAUSE can use GRANTED BY clause
336068904|-901|42000|INCREMENT BY 0 is an illegal option for identity column @1 of table @2
336068905|||Concurrent ALTER DATABASE is not supported
336068906|||Incompatible ALTER DATABASE clauses: '@1' and '@2'
336068907|-901|42000|no @1 privilege with grant option on DDL @2
336068908|-901|42000|no @1 privilege with grant option on object @2
336068909|-901|42000|Function @1 does not exist
336068910|-901|42000|Procedure @1 does not exist
336068911|-901|42000|Package @1 does not exist
336068912|-901|42000|Trigger @1 does not exist
336068913|-901|42000|View @1 does not exist
336068914|-901|42000|Table @1 does not exist
336068915|-901|42000|Exception @1 does not exist
336068916|-901|42000|Generator/Sequence @1 does not exist
336068917|-901|42000|Field @1 of table @2 does not exist
336068918|||Trigger @1 already exists
336068919|||Domain @1 already exists
336068920|||Collation @1 already exists
336068921|||Package @1 already exists
336068922|-901|42000|Index schema (@1) must match table schema (@2)
336068923|-901|42000|Trigger schema (@1) must match table schema (@2)
336068924|||Schema @1 already exists
336068925|-607|28000|Cannot ALTER or DROP SYSTEM schema
336068926|-607|HY000|Cannot DROP schema @1 because it has objects
336068927|-607|28000|Cannot CREATE/ALTER/DROP @1 in SYSTEM schema
336068928|-607|HY000|Schema name @1 is reserved and cannot be created
336068929|-901|42000|Cannot infer schema name as there is no valid schema in the search path
336068930|||Blob filter @1 already exists
336068931|-612|42000|Column @1 already exists in table @2
336068932|||Constant @1 not found
336068933|||Constant @1 already exists
336068934|||The constant @1 must be initialized by a constant expression
336068935|-104|42000|Function @1 cannot change between aggregate and non-aggregate
336068936|||Can't validate inactive index
336068937|||Can't validate non-unique index
336068938|||Index uniqueness already validated
336068939|||Uniqueness validation of the index @1 failed
336068940|-901|42000|Tablespace @1 not found
336068941|-901|42000|Cannot set tablespace for @1
336068942|-901|42000|Cannot set tablespace for temporary index @1
336068943|-901|42000|Tablespace @1 already exists
336068944|-901|42000|Cannot ALTER or DROP system tablespace @1
336330752|||could not locate appropriate error message
336330753|-901|00000|found unknown switch
336330754|-901|00000|page size parameter missing
336330755|-901|00000|Page size specified (@1) greater than limit (32768 bytes)
336330756|-901|00000|redirect location for output is not specified
336330757|-901|00000|conflicting switches for backup/restore
336330758|-901|00000|device type @1 not known
336330759|-901|00000|protection is not there yet
336330760|-901|00000|page size is allowed only on restore or create
336330761|-901|00000|multiple sources or destinations specified
336330762|-901|00000|requires both input and output filenames
336330763|-901|00000|input and output have the same name.  Disallowed.
336330764|-901|00000|expected page size, encountered "@1"
336330765|-901|00000|REPLACE specified, but the first file @1 is a database
336330766|-901|00000|database @1 already exists.  To replace it, use the -REP switch
336330767|-901|00000|device type not specified
336330768|||cannot create APOLLO tape descriptor file @1
336330769|||cannot set APOLLO tape descriptor attribute for @1
336330770|||cannot create APOLLO cartridge descriptor file @1
336330771|||cannot close APOLLO tape descriptor file @1
336330772|-901|00000|gds_$blob_info failed
336330773|-901|00000|do not understand BLOB INFO item @1
336330774|-901|00000|gds_$get_segment failed
336330775|-901|00000|gds_$close_blob failed
336330776|-901|00000|gds_$open_blob failed
336330777|-901|00000|Failed in put_blr_gen_id
336330778|-901|00000|data type @1 not understood
336330779|-901|00000|gds_$compile_request failed
336330780|-901|00000|gds_$start_request failed
336330781|-901|00000|gds_$receive failed
336330782|-901|00000|gds_$release_request failed
336330783|-901|00000|gds_$database_info failed
336330784|-901|00000|Expected database description record
336330785|-901|00000|failed to create database @1
336330786|-901|00000|RESTORE: decompression length error
336330787|-901|00000|cannot find table @1
336330788|-901|00000|Cannot find column for BLOB
336330789|-901|00000|gds_$create_blob failed
336330790|-901|00000|gds_$put_segment failed
336330791|-901|00000|expected record length
336330792|-901|00000|wrong length record, expected @1 encountered @2
336330793|-901|00000|expected data attribute
336330794|-901|00000|Failed in store_blr_gen_id
336330795|-901|00000|do not recognize record type @1
336330796|-901|00000|Expected backup version 1..10.  Found @1
336330797|-901|00000|expected backup description record
336330798|-901|00000|string truncated
336330799|-901|00000|warning -- record could not be restored
336330800|-901|00000|gds_$send failed
336330801|-901|00000|no table name for data
336330802|-901|00000|unexpected end of file on backup file
336330803|-901|00000|database format @1 is too old to restore to
336330804|-901|00000|array dimension for column @1 is invalid
336330805|||expected array version number @1 but instead found @2
336330806|||expected array dimension @1 but instead found @2
336330807|-901|00000|Expected XDR record length
336330808|||Unexpected I/O error while @1 backup file
336330809|||adding file @1, starting at page @2
336330810|||array
336330811|||backup
336330812|||    @1B(ACKUP_DATABASE)    backup database to file
336330813|||		backup file is compressed
336330814|||    @1D(EVICE)             backup file device type on APOLLO (CT or MT)
336330815|||    @1M(ETA_DATA)          backup or restore metadata only
336330816|||blob
336330817|-901|00000|cannot open backup file @1
336330818|-901|00000|cannot open status and error output file @1
336330819|||closing file, committing, and finishing
336330820|||committing metadata
336330821|||commit failed on table @1
336330822|||committing secondary files
336330823|||creating index @1
336330824|||committing data for table @1
336330825|||    @1C(REATE_DATABASE)    create database from backup file (restore)
336330826|||created database @1, page_size @2 bytes
336330827|||creating file @1
336330828|||creating indexes
336330829|||database @1 has a page size of @2 bytes.
336330830|||    @1I(NACTIVE)           deactivate indexes during restore
336330831|||do not understand BLOB INFO item @1
336330832|||do not recognize @1 attribute @2 -- continuing
336330833|||error accessing BLOB column @1 -- continuing
336330834|||Exiting before completion due to errors
336330835|||Exiting before completion due to errors
336330836|||column
336330837|||file
336330838|||file length
336330839|||filter
336330840|||finishing, closing, and going home
336330841|||function
336330842|||function argument
336330843|||gbak version @1
336330844|||domain
336330845|||index
336330846|||trigger @1 is invalid
336330847|||legal switches are:
336330848|||length given for initial file (@1) is less than minimum (@2)
336330849|||    @1E(XPAND)             no data compression
336330850|||    @1L(IMBO)              ignore transactions in limbo
336330851|||    @1O(NE_AT_A_TIME)      restore one table at a time
336330852|||opened file @1
336330853|||    @1P(AGE_SIZE)          override default page size
336330854|||page size
336330855|||page size specified (@1 bytes) rounded up to @2 bytes
336330856|||    @1Z                    print version number
336330857|||privilege
336330858|||     @1 records ignored
336330859|||   @1 records restored
336330860|||@1 records written
336330861|||    @1Y  <path>            redirect/suppress status message output
336330862|||Reducing the database page size from @1 bytes to @2 bytes
336330863|||table
336330864|||    @1REP(LACE_DATABASE)   replace database from backup file (restore)
336330865|||    @1V(ERIFY)             report each action taken
336330866|||restore failed for record in table @1
336330867|||    restoring column @1
336330868|||    restoring file @1
336330869|||    restoring filter @1
336330870|||restoring function @1
336330871|||    restoring argument for function @1
336330872|||     restoring gen id value of: @1
336330873|||restoring domain @1
336330874|||    restoring index @1
336330875|||    restoring privilege for user @1
336330876|||restoring data for table @1
336330877|||restoring security class @1
336330878|||    restoring trigger @1
336330879|||    restoring trigger message for @1
336330880|||    restoring type @1 for column @2
336330881|||started transaction
336330882|||starting transaction
336330883|||security class
336330884|||switches can be abbreviated to the unparenthesized characters
336330885|||transportable backup -- data in XDR format
336330886|||trigger
336330887|||trigger message
336330888|||trigger type
336330889|||unknown switch "@1"
336330890|||validation error on column in table @1
336330891|||    Version(s) for database "@1"
336330892|||view
336330893|||    writing argument for function @1
336330894|||    writing data for table @1
336330895|||     writing gen id of: @1
336330896|||         writing column @1
336330897|||    writing filter @1
336330898|||writing filters
336330899|||    writing function @1
336330900|||writing functions
336330901|||    writing domain @1
336330902|||writing domains
336330903|||    writing index @1
336330904|||    writing privilege for user @1
336330905|||    writing table @1
336330906|||writing tables
336330907|||    writing security class @1
336330908|||    writing trigger @1
336330909|||    writing trigger message for @1
336330910|||writing trigger messages
336330911|||writing triggers
336330912|||    writing type @1 for column @2
336330913|||writing types
336330914|||writing shadow files
336330915|||    writing shadow file @1
336330916|||writing id generators
336330917|||    writing generator @1 value @2
336330918|||readied database @1 for backup
336330919|||restoring table @1
336330920|||type
336330921|||gbak:
336330922|||committing metadata for table @1
336330923|||error committing metadata for table @1
336330924|||    @1K(ILL)               restore without creating shadows
336330925|||cannot commit index @1
336330926|||cannot commit files
336330927|||    @1T(RANSPORTABLE)      transportable backup -- data in XDR format
336330928|||closing file, committing, and finishing. @1 bytes written
336330929|||    @1G(ARBAGE_COLLECT)    inhibit garbage collection
336330930|||    @1IG(NORE)             ignore bad checksums
336330931|||	column @1 used in index @2 seems to have vanished
336330932|||index @1 omitted because @2 of the expected @3 keys were found
336330933|||    @1FA(CTOR)             blocking factor
336330934|-901|00000|blocking factor parameter missing
336330935|-901|00000|expected blocking factor, encountered "@1"
336330936|-901|00000|a blocking factor may not be used in conjunction with device CT
336330937|||restoring generator @1 value: @2
336330938|||    @1OL(D_DESCRIPTIONS)   save old style metadata descriptions
336330939|||    @1N(O_VALIDITY)        do not restore database validity conditions
336330940|-901|00000|user name parameter missing
336330941|-901|00000|password parameter missing
336330942|||    @1PAS(SWORD)           Firebird password
336330943|||    @1USER                 Firebird user name
336330944|||writing stored procedures
336330945|||writing stored procedure @1
336330946|||writing parameter @1 for stored procedure
336330947|||restoring stored procedure @1
336330948|||    restoring parameter @1 for stored procedure
336330949|||writing exceptions
336330950|||writing exception @1
336330951|||restoring exception @1
336330952|-901|00000| missing parameter for the number of bytes to be skipped
336330953|-901|00000|expected number of bytes to be skipped, encountered "@1"
336330954|||adjusting an invalid decompression length from @1 to @2
336330955|||skipped @1 bytes after reading a bad attribute @2
336330956|||    @1S(KIP_BAD_DATA)      skip number of bytes after reading bad data
336330957|||skipped @1 bytes looking for next valid attribute, encountered attribute @2
336330958|||writing table constraints
336330959|||writing constraint @1
336330960|||table constraint
336330961|||writing referential constraints
336330962|||writing check constraints
336330963|||writing character sets
336330964|||writing collations
336330965|-901|00000|character set
336330966|||writing character set @1
336330967|-901|00000|collation
336330968|||writing collation @1
336330972|-901|00000|Unexpected I/O error while reading from backup file
336330973|-901|00000|Unexpected I/O error while writing to backup file
336330974|||  Could not open file name "@1"
336330975|||  Could not write to file "@1"
336330976|||  Could not read from file "@1"
336330977|||Done with volume #@1, "@2"
336330978|||	Press return to reopen that file, or type a new 	name followed by return to open a different file.
336330979|||Type a file name to open and hit return
336330980|||  Name: 
336330981|||  ERROR: Backup incomplete
336330982|||Expected backup start time @1, found @2
336330983|||Expected backup database @1, found @2
336330984|||Expected volume number @1, found volume @2
336330985|-901|00000|could not drop database @1 (no privilege or database might be in use)
336330986|||Skipped bad security class entry: @1
336330987|||Unknown V3 SUB_TYPE: @1 in FIELD: @2.
336330988|||Converted V3 sub_type: @1 to character_set_id: @2 and collate_id: @3.
336330989|||Converted V3 scale: @1 to character_set_id: @2 and callate_id: @3.
336330990|-901|00000|System memory exhausted
336330991|||    @1NT                   Non-Transportable backup file format
336330992|||Index "@1" failed to activate because:
336330993|||  The unique index has duplicate values or NULLs.
336330994|||  Delete or Update duplicate values or NULLs, and activate index with
336330995|||  ALTER INDEX "@1" ACTIVE;
336330996|||  Not enough disk space to create the sort file for an index.
336330997|||  Set the TMP environment variable to a directory on a filesystem that does have enough space, and activate index with
336330998|||Database is not online due to failure to activate one or more indices.
336330999|||Run gfix -online to bring database online without active indices.
336331000|||writing SQL roles
336331001|||    writing SQL role: @1
336331002|-901|00000|SQL role
336331003|||    restoring SQL role: @1
336331004|||    @1RO(LE)               Firebird SQL role
336331005|-901|00000|SQL role parameter missing
336331006|||    @1CO(NVERT)            backup external files as tables
336331007|||gbak: WARNING:
336331008|||gbak: ERROR:
336331009|||    @1BU(FFERS)            override page buffers default
336331010|-901|00000|page buffers parameter missing
336331011|-901|00000|expected page buffers, encountered "@1"
336331012|-901|00000|page buffers is allowed only on restore or create
336331013|||Starting with volume #@1, "@2"
336331014|-901|00000|size specification either missing or incorrect for file @1
336331015|-901|00000|file @1 out of sequence
336331016|-901|00000|can't join -- one of the files missing
336331017|-901|00000| standard input is not supported when using join operation
336331018|-901|00000|standard output is not supported when using split operation or in verbose mode
336331019|-901|00000|backup file @1 might be corrupt
336331020|-901|00000|database file specification missing
336331021|-901|00000|can't write a header record to file @1
336331022|-901|00000|free disk space exhausted
336331023|-901|00000|file size given (@1) is less than minimum allowed (@2)
336331024|||Warning -- free disk space exhausted for file @1, the rest of the bytes (@2) will be written to file @3
336331025|-901|00000|service name parameter missing
336331026|-901|00000|Cannot restore over current database, must be SYSDBA or owner of the existing database.
336331028|||    @1USE_(ALL_SPACE)      do not reserve space for record versions
336331029|||    @1SE(RVICE)            use services manager
336331030|||    @1MO(DE) <access>      "read_only" or "read_write" access
336331031|-901|00000|"read_only" or "read_write" required
336331032|||setting database to read-only access
336331033|-901|00000|just data ignore all constraints etc.
336331034|-901|00000|restoring data only ignoring foreign key, unique, not null & other constraints
336331035|||closing file, committing, and finishing. @1 bytes written
336331036|||    @1R(ECREATE_DATABASE) [O(VERWRITE)] create (or replace if OVERWRITE used)\n				database from backup file (restore)
336331037|||    activating and creating deferred index @1
336331038|||check constraint
336331039|||exception
336331040|||array dimensions
336331041|||generator
336331042|||procedure
336331043|||procedure parameter
336331044|||referential constraint
336331045|||type (in RDB$TYPES)
336331046|||    @1NOD(BTRIGGERS)       do not run database triggers
336331047|||    @1TRU(STED)            use trusted authentication
336331048|||writing names mapping
336331049|||    writing map for @1
336331050|||    restoring map for @1
336331051|||name mapping
336331052|||cannot restore arbitrary mapping
336331053|||restoring names mapping
336331054|||    @1FIX_FSS_D(ATA)       fix malformed UNICODE_FSS data
336331055|||    @1FIX_FSS_M(ETADATA)   fix malformed UNICODE_FSS metadata
336331056|||Character set parameter missing
336331057|||Character set @1 not found
336331058|||    @1FE(TCH_PASSWORD)     fetch password from file
336331059|||too many passwords provided
336331060|||could not open password file @1, errno @2
336331061|||could not read password file @1, errno @2
336331062|||empty password file @1
336331063|||Attribute @1 was already processed for exception @2
336331064|||Skipping attribute @1 because the message already exists for exception @2
336331065|||Trying to recover from unexpected attribute @1 due to wrong message length for exception @2
336331066|||Attribute not specified for storing text bigger than 255 bytes
336331067|||Unable to store text bigger than 65536 bytes
336331068|||Failed while adjusting the security class name
336331069|||Usage:
336331070|||     gbak -b <db set> <backup set> [backup options] [general options]
336331071|||     gbak -c <backup set> <db set> [restore options] [general options]
336331072|||     <db set> = <database> | <db1 size1>...<dbN> (size in db pages)
336331073|||     <backup set> = <backup> | <bk1 size1>...<bkN> (size in bytes = n[K|M|G])
336331074|||     -recreate overwrite and -replace can be used instead of -c
336331075|||backup options are:
336331076|||restore options are:
336331077|||general options are:
336331078|-901|00000|verbose interval value parameter missing
336331079|-901|00000|verbose interval value cannot be smaller than @1
336331080|||    @1VERBI(NT) <n>        verbose information with explicit interval
336331081|-901|00000|verify (verbose) and verbint options are mutually exclusive
336331082|-901|00000|option -@1 is allowed only on restore or create
336331083|-901|00000|option -@1 is allowed only on backup
336331084|-901|00000|options -@1 and -@2 are mutually exclusive
336331085|-901|00000|parameter for option -@1 was already specified with value "@2"
336331086|-901|00000|option -@1 was already specified
336331087|||writing package @1
336331088|||writing packages
336331089|||restoring package @1
336331090|||package
336331091|-901|00000|dependency depth greater than @1 for view @2
336331092|-901|00000|value greater than @1 when calculating length of rdb$db_key for view @2
336331093|-901|00000|Invalid metadata detected. Use -FIX_FSS_METADATA option.
336331094|-901|00000|Invalid data detected. Use -FIX_FSS_DATA option.
336331095|||text for attribute @1 is too large in @2, truncating to @3 bytes
336331096|-901|00000|Expected backup version @2..@3.  Found @1
336331097|||    writing view @1
336331098|||    table @1 is a view
336331099|||writing security classes
336331100|-901|00000|database format @1 is too old to backup
336331101|||backup version is @1
336331102|||adjusting system generators
336331103|||Error closing database, but backup file is OK
336331104|||database
336331105|||required mapping attributes are missing in backup file
336331106|||missing regular expression to skip tables
336331107|||    @1SKIP_D(ATA)          skip data for table
336331108|||regular expression to skip tables was already set
336331109|||adjusting views dbkey length
336331110|||updating ownership of packages, procedures and tables
336331111|||adding missing privileges
336331112|||adjusting the ONLINE and FORCED WRITES flags
336331113|||    @1ST(ATISTICS) TDRW    show statistics:
336331114|||        T                 time from start
336331115|||        D                 delta time
336331116|||        R                 page reads
336331117|||        W                 page writes
336331118|||statistics parameter missing
336331119|||wrong char "@1" at statistics parameter
336331120|||too many chars at statistics parameter
336331121|||total statistics
336331122|||could not append BLOB data to batch
336331123|||could not start batch when restoring table @1, trying old way
336331124|||    @1KEYNAME              name of a key to be used for encryption
336331125|||    @1CRYPT                crypt plugin name
336331126|||    @1ZIP                  backup file is in zip compressed format
336331127|||Keyname parameter missing
336331128|||Key holder parameter missing but backup file is encrypted
336331129|||CryptPlugin parameter missing
336331130|||Unknown crypt plugin name - use -CRYPT switch
336331131|||Inflate error @1
336331132|||Deflate error @1
336331133|||Key holder parameter missing
336331134|||    @1KEYHOLDER            name of a key holder plugin
336331135|||Decompression stream init error @1
336331136|||Compression stream init error @1
336331137|||Invalid reply from getInfo() when waiting for DB encryption
336331138|||Problems with just created database encryption
336331139|||Skipped trigger @1 on system table @2
336331140|||    @1INCLUDE(_DATA)       backup data of table(s)
336331141|||missing regular expression to include tables
336331142|||regular expression to include tables was already set
336331143|||writing database create grants
336331144|||    database create grant for @1
336331145|||    restoring database create grant for @1
336331146|||restoring database create grants
336331147|||database create grant
336331148|||writing publications
336331149|||    writing publication @1
336331150|||    writing publication for table @1
336331151|||restoring publication @1
336331152|||publication
336331153|||restoring publication for table @1
336331154|||publication for table
336331155|||    @1REPLICA <mode>      "none", "read_only" or "read_write" replica mode
336331156|||"none", "read_only" or "read_write" required
336331157|||could not access batch parameters
336331158|||    @1PAR(ALLEL)           parallel workers
336331159|||parallel workers parameter missing
336331160|||expected parallel workers, encountered "@1"
336331161|||    @1D(IRECT_IO)          direct IO for backup file(s)
336331162|||use up to @1 parallel workers
336331163|||writing schema @1
336331164|||writing schemas
336331165|||restoring schema @1
336331166|||schema
336331167|||    @1SKIP_SCHEMA_D(ATA)    skip data for schema
336331168|||    @1INCLUDE_SCHEMA_D(ATA) backup data of schema(s)
336331169|||missing regular expression to skip schemas
336331170|||missing regular expression to include schemas
336331171|||regular expression to skip schemas was already set
336331172|||regular expression to include schemas was already set
336331173|||migrating @1 plugin objects to schema @2
336331174|||error migrating @1 plugin objects to schema @2. Plugin objects will be in inconsistent state:
336331175|-901|00000|writing constants
336331176|-901|00000|writing constant %s
336331177|-901|00000|constant (in RDB$CONSTANTS)
336331178|-901|00000|restoring constant %s
336331179|||skipping data for table @1
336331180|-901|00000|invalid column @1 in table @2: @3
336331181|-901|00000|invalid record length for table @1
336331182|-901|00000|FAST_PATH requires the -service option
336331183|||    @1FAST(_PATH)          fast-path data transfer (requires -service)
336331184|-901|00000|cannot obtain transaction snapshot number for FAST_PATH backup
336331185|||writing tablespaces
336331186|||writing tablespace @1
336331187|||restoring tablespace @1
336331188|||tablespace
336331189|||    @1TS_MAP(PING_FILE) <mapping file>         mapping file for tablespaces
336331190|||path to tablespace @1 is not specified (original path: "@2")
336331191|||    @1TS_ORIG(INAL_PATHS)        restore tablespaces to their original paths
336331192|||    @1TS <tablespace> <path>     set a path for a tablespace
336331193|||parameter for option -@1 is missing
336331194|||cannot open mapping file "@1"
336331195|||Relation @1 was unexpectedly dropped and will be skipped
336396289|||Firebird error
336396362|||Rollback not performed
336396364|||Connection error
336396365|||Connection not established
336396366|||Connection authorization failure.
336396375|||deadlock
336396376|||Unsuccessful execution caused by deadlock.
336396377|||record from transaction @1 is stuck in limbo
336396379|||operation completed with errors
336396382|||the SQL statement cannot be executed
336396384|||Unsuccessful execution caused by an unavailable resource.
336396386|||Unsuccessful execution caused by a system error that precludes successful execution of subsequent statements
336396387|||Unsuccessful execution caused by system error that does not preclude successful execution of subsequent statements
336396446|||Wrong numeric type
336396447|||too many versions
336396448|||intermediate journal file full
336396449|||journal file wrong format
336396450|||database @1 shutdown in @2 seconds
336396451|||restart shared cache manager
336396452|||exception @1
336396453|||bad checksum
336396454|||refresh range number @1 not found
336396455|||expression evaluation not supported
336396456|||FOREIGN KEY column count does not match PRIMARY KEY
336396457|||Attempt to define a second PRIMARY KEY for the same table
336396458|||column used with aggregate
336396459|||invalid column reference
336396460|||invalid key position
336396461|||invalid direction for find operation
336396462|||Invalid statement handle
336396463|||invalid lock handle
336396464|||invalid lock level @1
336396465|||invalid bookmark handle
336396468|||wrong or obsolete version
336396471|||The INSERT, UPDATE, DELETE, DDL or authorization statement cannot be executed because the transaction is inquiry only
336396472|||external file could not be opened for output
336396477|||multiple rows in singleton select
336396478|||No subqueries permitted for VIEW WITH CHECK OPTION
336396479|||DISTINCT, GROUP or HAVING not permitted for VIEW WITH CHECK OPTION
336396480|||Only one table allowed for VIEW WITH CHECK OPTION
336396481|||No WHERE clause for VIEW WITH CHECK OPTION
336396482|||Only simple column names permitted for VIEW WITH CHECK OPTION
336396484|||An error was found in the application program input parameters for the SQL statement.
336396485|||Invalid insert or update value(s): object columns are constrained - no 2 table rows can have duplicate column values
336396486|||Arithmetic overflow or division by zero has occurred.
336396594|||cannot access column @1 in view @2
336396595|||Too many concurrent executions of the same request
336396596|||maximum indexes per table (@1) exceeded
336396597|||new record size of @1 bytes is too big
336396598|||segments not allowed in expression index @1
336396599|||wrong page type
336396603|||invalid ARRAY or BLOB operation
336396611|||@1 extension error
336396624|||key size exceeds implementation restriction for index "@1"
336396625|||definition error for index @1
336396628|||cannot create index
336396651|||duplicate specification of @1 - not supported
336396663|||The insert failed because a column definition includes validation constraints.
336396670|||Cannot delete object referenced by another object
336396671|||Cannot modify object referenced by another object
336396672|||Object is referenced by another object
336396673|||lock on conflicts with existing lock
336396681|||This operation is not defined for system tables.
336396683|||Inappropriate self-reference of column
336396684|||Illegal array dimension range
336396687|||database or file exists
336396688|||sort error: corruption in data structure
336396689|||node not supported
336396690|||Shadow number must be a positive integer
336396691|||Preceding file did not specify length, so @1 must include starting page number
336396692|||illegal operation when at beginning of stream
336396693|||the current position is on a crack
336396735|||cannot modify an existing user privilege
336396736|||user does not have the privilege to perform operation
336396737|||This user does not have privilege to perform this operation on this object.
336396756|||transaction marked invalid by I/O error
336396757|||Cannot prepare a CREATE DATABASE/SCHEMA statement
336396758|||violation of FOREIGN KEY constraint "@1"
336396769|||The prepare statement identifies a prepare statement with an open cursor
336396770|||Unknown statement or request
336396778|||Attempt to update non-updatable cursor
336396780|||The cursor identified in the UPDATE or DELETE statement is not positioned on a row.
336396784|||Unknown cursor
336396786|||The cursor identified in an OPEN statement is already open.
336396787|||The cursor identified in a FETCH or CLOSE statement is not open.
336396875|||Overflow occurred during data type conversion.
336396881|||null segment of UNIQUE KEY
336396882|||subscript out of bounds
336396886|||data operation not supported
336396887|||invalid comparison operator for find operation
336396974|||Cannot transliterate character between character sets
336396975|||count of column list and variable list do not match
336396985|||Incompatible column/host variable data type
336396991|||Operation violates CHECK constraint @1 on view or table
336396992|||internal Firebird consistency check (invalid RDB$CONSTRAINT_TYPE)
336396993|||Cannot update constraints (RDB$RELATION_CONSTRAINTS).
336396994|||Cannot delete CHECK constraint entry (RDB$CHECK_CONSTRAINTS)
336396995|||Cannot update constraints (RDB$CHECK_CONSTRAINTS).
336396996|||Cannot update constraints (RDB$REF_CONSTRAINTS).
336396997|||Column used in a PRIMARY constraint must be NOT NULL.
336397004|||index @1 cannot be used in the specified plan
336397005|||table @1 is referenced in the plan but not the from list
336397006|||the table @1 is referenced twice; use aliases to differentiate
336397007|||table @1 is not referenced in plan
336397027|||Log file specification partition error
336397028|||Cache or Log redefined
336397029|||Write-ahead Log with shadowing configuration not allowed
336397030|||Overflow log specification required for round-robin log
336397031|||WAL defined; Cache Manager must be started first
336397033|||Write-ahead Log without shared cache configuration not allowed
336397034|||Cannot start WAL writer for the database @1
336397035|||WAL writer synchronization error for the database @1
336397036|||WAL setup error.  Please see Firebird log.
336397037|||WAL buffers cannot be increased.  Please see Firebird log.
336397038|||WAL writer - Journal server communication error.  Please see Firebird log.
336397039|||WAL I/O error.  Please see Firebird log.
336397040|||Unable to roll over; please see Firebird log.
336397041|||obsolete
336397042|||obsolete
336397043|||obsolete
336397044|||obsolete
336397045|||database does not use Write-ahead Log
336397046|||Cannot roll over to the next log file @1
336397047|||obsolete
336397048|||obsolete
336397049|||Cache or Log size too small
336397050|||Log record header too small at offset @1 in log file @2
336397051|||Incomplete log record at offset @1 in log file @2
336397052|||Unexpected end of log file @1 at offset @2
336397053|||Database name in the log file @1 is different
336397054|||Log file @1 not closed properly; database recovery may be required
336397055|||Log file @1 not latest in the chain but open flag still set
336397056|||Invalid version of log file @1
336397057|||Log file header of @1 too small
336397058|||obsolete
336397069|||table @1 is not defined
336397080|||invalid ORDER BY clause
336397082|||Column does not belong to referenced table
336397083|||column @1 is not defined in table @2
336397084|||Undefined name
336397085|||Ambiguous column reference.
336397116|||function @1 is not defined
336397117|||Invalid data type, length, or value
336397118|||Invalid number of arguments
336397126|||dbkey not available for multi-table views
336397130|||number of columns does not match select list
336397131|||must specify column name for view select expression
336397133|||@1 is not a valid base table of the specified view
336397137|||This column cannot be updated because it is derived from an SQL function or expression.
336397138|||The object of the INSERT, DELETE or UPDATE statement is a view for which the requested operation is not permitted.
336397183|||Invalid String
336397184|||Invalid token
336397185|||Invalid numeric literal
336397203|||An error occurred while trying to update the security database
336397204|||non-SQL security class defined
336397205|-804|HY000|ODS versions before ODS@1 are not supported
336397206|-607|42S02|Table @1 does not exist
336397207|-607|42S02|View @1 does not exist
336397208|-206|42000|At line @1, column @2
336397209|-206|42000|At unknown line and column
336397210|-206|HY000|Column @1 cannot be repeated in @2 statement
336397211|-901|07002|Too many values (more than @1) in member list to match against
336397212|-607|HY000|Array and BLOB data types not allowed in computed field
336397213|-637|00000|Implicit domain name @1 not allowed in user created domain
336397214|-607|42000|scalar operator used on field @1 which is not an array
336397215|-104|54011|cannot sort on more than 255 items
336397216|-104|54011|cannot group on more than 255 items
336397217|-104|42000|Cannot include the same field (@1.@2) twice in the ORDER BY clause with conflicting sorting options
336397218|-104|54001|column list from derived table @1 has more columns than the number of items in its SELECT statement
336397219|-104|54001|column list from derived table @1 has less columns than the number of items in its SELECT statement
336397220|-104|42000|no column name specified for column number @1 in derived table @2
336397221|-104|42000|column @1 was specified multiple times for derived table @2
336397222|-104|42000|Internal dsql error: alias type expected by pass1_expand_select_node
336397223|-104|42000|Internal dsql error: alias type expected by pass1_field
336397224|-104|42000|Internal dsql error: column position out of range in pass1_union_auto_cast
336397225|-104|42000|Recursive CTE member (@1) can refer itself only in FROM clause
336397226|-104|42000|CTE '@1' has cyclic dependencies
336397227|-104|42000|Recursive member of CTE can't be member of an outer join
336397228|-104|42000|Recursive member of CTE can't reference itself more than once
336397229|-104|42000|Recursive CTE (@1) must be an UNION
336397230|-104|42000|CTE '@1' defined non-recursive member after recursive
336397231|-104|42000|Recursive member of CTE '@1' has @2 clause
336397232|-104|42000|Recursive members of CTE (@1) must be linked with another members via UNION ALL
336397233|-104|42000|Non-recursive member is missing in CTE '@1'
336397234|-104|42000|WITH clause can't be nested
336397235|-104|42000|column @1 appears more than once in USING clause
336397236|-901|HY000|feature is not supported in dialect @1
336397237|-104|42000|CTE "@1" is not used in query
336397238|-104|42000|column @1 appears more than once in ALTER VIEW
336397239|-901|HY000|@1 is not supported inside IN AUTONOMOUS TRANSACTION block
336397240|-833|42000|Unknown node type @1 in dsql/GEN_expr
336397241|-833|42000|Argument for @1 in dialect 1 must be string or numeric
336397242|-833|42000|Argument for @1 in dialect 3 must be numeric
336397243|-833|42000|Strings cannot be added to or subtracted from DATE or TIME types
336397244|-833|42000|Invalid data type for subtraction involving DATE, TIME or TIMESTAMP types
336397245|-833|42000|Adding two DATE values or two TIME values is not allowed
336397246|-833|42000|DATE value cannot be subtracted from the provided data type
336397247|-833|42000|Strings cannot be added or subtracted in dialect 3
336397248|-833|42000|Invalid data type for addition or subtraction in dialect 3
336397249|-833|42000|Invalid data type for multiplication in dialect 1
336397250|-833|42000|Strings cannot be multiplied in dialect 3
336397251|-833|42000|Invalid data type for multiplication in dialect 3
336397252|-833|42000|Division in dialect 1 must be between numeric data types
336397253|-833|42000|Strings cannot be divided in dialect 3
336397254|-833|42000|Invalid data type for division in dialect 3
336397255|-833|42000|Strings cannot be negated (applied the minus operator) in dialect 3
336397256|-833|42000|Invalid data type for negation (minus operator)
336397257|-104|54011|Cannot have more than 255 items in DISTINCT / UNION DISTINCT list
336397258|-901|42000|ALTER CHARACTER SET @1 failed
336397259|-901|42000|COMMENT ON @1 failed
336397260|-901|42000|CREATE FUNCTION @1 failed
336397261|-901|42000|ALTER FUNCTION @1 failed
336397262|-901|42000|CREATE OR ALTER FUNCTION @1 failed
336397263|-901|42000|DROP FUNCTION @1 failed
336397264|-901|42000|RECREATE FUNCTION @1 failed
336397265|-901|42000|CREATE PROCEDURE @1 failed
336397266|-901|42000|ALTER PROCEDURE @1 failed
336397267|-901|42000|CREATE OR ALTER PROCEDURE @1 failed
336397268|-901|42000|DROP PROCEDURE @1 failed
336397269|-901|42000|RECREATE PROCEDURE @1 failed
336397270|-901|42000|CREATE TRIGGER @1 failed
336397271|-901|42000|ALTER TRIGGER @1 failed
336397272|-901|42000|CREATE OR ALTER TRIGGER @1 failed
336397273|-901|42000|DROP TRIGGER @1 failed
336397274|-901|42000|RECREATE TRIGGER @1 failed
336397275|-901|42000|CREATE COLLATION @1 failed
336397276|-901|42000|DROP COLLATION @1 failed
336397277|-901|42000|CREATE DOMAIN @1 failed
336397278|-901|42000|ALTER DOMAIN @1 failed
336397279|-901|42000|DROP DOMAIN @1 failed
336397280|-901|42000|CREATE EXCEPTION @1 failed
336397281|-901|42000|ALTER EXCEPTION @1 failed
336397282|-901|42000|CREATE OR ALTER EXCEPTION @1 failed
336397283|-901|42000|RECREATE EXCEPTION @1 failed
336397284|-901|42000|DROP EXCEPTION @1 failed
336397285|-901|42000|CREATE SEQUENCE @1 failed
336397286|-901|42000|CREATE TABLE @1 failed
336397287|-901|42000|ALTER TABLE @1 failed
336397288|-901|42000|DROP TABLE @1 failed
336397289|-901|42000|RECREATE TABLE @1 failed
336397290|-901|42000|CREATE PACKAGE @1 failed
336397291|-901|42000|ALTER PACKAGE @1 failed
336397292|-901|42000|CREATE OR ALTER PACKAGE @1 failed
336397293|-901|42000|DROP PACKAGE @1 failed
336397294|-901|42000|RECREATE PACKAGE @1 failed
336397295|-901|42000|CREATE PACKAGE BODY @1 failed
336397296|-901|42000|DROP PACKAGE BODY @1 failed
336397297|-901|42000|RECREATE PACKAGE BODY @1 failed
336397298|-901|42000|CREATE VIEW @1 failed
336397299|-901|42000|ALTER VIEW @1 failed
336397300|-901|42000|CREATE OR ALTER VIEW @1 failed
336397301|-901|42000|RECREATE VIEW @1 failed
336397302|-901|42000|DROP VIEW @1 failed
336397303|-901|42000|DROP SEQUENCE @1 failed
336397304|-901|42000|RECREATE SEQUENCE @1 failed
336397305|-901|42000|DROP INDEX @1 failed
336397306|-901|42000|DROP FILTER @1 failed
336397307|-901|42000|DROP SHADOW @1 failed
336397308|-901|42000|DROP ROLE @1 failed
336397309|-901|42000|DROP USER @1 failed
336397310|-901|42000|CREATE ROLE @1 failed
336397311|-901|42000|ALTER ROLE @1 failed
336397312|-901|42000|ALTER INDEX @1 failed
336397313|-901|42000|ALTER DATABASE failed
336397314|-901|42000|CREATE SHADOW @1 failed
336397315|-901|42000|DECLARE FILTER @1 failed
336397316|-901|42000|CREATE INDEX @1 failed
336397317|-901|42000|CREATE USER @1 failed
336397318|-901|42000|ALTER USER @1 failed
336397319|-901|42000|GRANT failed
336397320|-901|42000|REVOKE failed
336397321|-104|42000|Recursive member of CTE cannot use aggregate or window function
336397322|-901|42000|@2 MAPPING @1 failed
336397323|-901|42000|ALTER SEQUENCE @1 failed
336397324|-901|42000|CREATE GENERATOR @1 failed
336397325|-901|42000|SET GENERATOR @1 failed
336397326|-104|42000|WITH LOCK can be used only with a single physical table
336397327|-104|42000|FIRST/SKIP cannot be used with OFFSET/FETCH or ROWS
336397328|-104|42000|WITH LOCK cannot be used with aggregates
336397329|-104|42000|WITH LOCK cannot be used with @1
336397330|-901|07002|Number of arguments (@1) exceeds the maximum (@2) number of EXCEPTION USING arguments
336397331|-901|42000|String literal with @1 bytes exceeds the maximum length of @2 bytes
336397332|-901|42000|String literal with @1 characters exceeds the maximum length of @2 characters for the @3 character set
336397333|-901|07002|Too many BEGIN...END nesting. Maximum level is @1
336397334|-901|42000|RECREATE USER @1 failed
336397335|-104|54001|the number of fields exceeds the limit for the @1 operator. Expected @2, received @3
336397336|-901|42000|CREATE SCHEMA @1 failed
336397337|-901|42000|DROP SCHEMA @1 failed
336397338|-901|42000|RECREATE SCHEMA @1 failed
336397339|-901|42000|ALTER SCHEMA @1 failed
336397340|-901|42000|CREATE OR ALTER SCHEMA @1 failed
336397341|-901|42000|CREATE CONSTANT @1 failed
336397342|-901|42000|ALTER CONSTANT @1 failed
336397343|-901|42000|CREATE OR ALTER CONSTANT @1 failed
336397344|-901|42000|CREATE TABLESPACE @1 failed
336397345|-901|42000|ALTER TABLESPACE @1 failed
336397346|-901|42000|CREATE OR ALTER TABLESPACE @1 failed
336397347|-901|42000|DROP TABLESPACE @1 failed
336397348|-901|42000|RECREATE TABLESPACE @1 failed
336461924|||Row not found for fetch, update or delete, or the result of a query is an empty table.
336461925|||segment buffer length shorter than expected
336462125|||Datatype needs modification
336462436|||Duplicate column or domain name found.
336723969|||GSEC>
336723970|||gsec
336723971|||ADD            add user
336723972|||DELETE         delete user
336723973|||DISPLAY        display user(s)
336723974|||MODIFY         modify user
336723975|||PW             user's password
336723976|||UID            user's ID
336723977|||GID            user's group ID
336723978|||PROJ           user's project name
336723979|||ORG            user's organization name
336723980|||FNAME          user's first name
336723981|||MNAME          user's middle name/initial
336723982|||LNAME          user's last name
336723983|-901|00000|unable to open database
336723984|-901|00000|error in switch specifications
336723985|-901|00000|no operation specified
336723986|-901|00000|no user name specified
336723987|-901|00000|add record error
336723988|-901|00000|modify record error
336723989|-901|00000|find/modify record error
336723990|-901|00000|record not found for user: @1
336723991|-901|00000|delete record error
336723992|-901|00000|find/delete record error
336723993|||users defined for node
336723994|||     user name                    uid   gid admin     full name
336723995|||------------------------------------------------------------------------------------------------
336723996|-901|00000|find/display record error
336723997|-901|00000|invalid parameter, no switch defined
336723998|-901|00000|operation already specified
336723999|-901|00000|password already specified
336724000|-901|00000|uid already specified
336724001|-901|00000|gid already specified
336724002|-901|00000|project already specified
336724003|-901|00000|organization already specified
336724004|-901|00000|first name already specified
336724005|-901|00000|middle name already specified
336724006|-901|00000|last name already specified
336724007|||gsec version
336724008|-901|00000|invalid switch specified
336724009|-901|00000|ambiguous switch specified
336724010|-901|00000|no operation specified for parameters
336724011|-901|00000|no parameters allowed for this operation
336724012|-901|00000|incompatible switches specified
336724013|||gsec utility - maintains user password database
336724014|||command line usage:
336724015|||<command> [ <parameter> ... ]
336724016|||interactive usage:
336724017|||available commands:
336724018|||adding a new user:
336724019|||add <name> [ <parameter> ... ]
336724020|||deleting a current user:
336724021|||delete <name>
336724022|||displaying all users:
336724023|||display
336724024|||displaying one user:
336724025|||display <name>
336724026|||modifying a user's parameters:
336724027|||modify <name> <parameter> [ <parameter> ... ]
336724028|||help:
336724029|||? (interactive only)
336724030|||help
336724031|||quit interactive session:
336724032|||quit (interactive only)
336724033|||available parameters:
336724034|||-pw <password>
336724035|||-uid <uid>
336724036|||-gid <uid>
336724037|||-proj <projectname>
336724038|||-org <organizationname>
336724039|||-fname <firstname>
336724040|||-mname <middlename>
336724041|||-lname <lastname>
336724042|||gsec - memory allocation error
336724043|||gsec error
336724044|-901|00000|Invalid user name (maximum 31 bytes allowed)
336724045|-901|00000|Warning - maximum 8 significant bytes of password used
336724046|-901|00000|database already specified
336724047|-901|00000|database administrator name already specified
336724048|-901|00000|database administrator password already specified
336724049|-901|00000|SQL role name already specified
336724050|||[ <options> ... ]
336724051|||available options:
336724052|||-user <database administrator name>
336724053|||-password <database administrator password>
336724054|||-role <database administrator SQL role name>
336724055|||-database <database to manage>
336724056|||-z
336724057|||displaying version number:
336724058|||z (interactive only)
336724059|||-trusted (use trusted authentication)
336724060|||invalid switch specified in interactive mode
336724061|||error closing security database
336724062|||error releasing request in security database
336724063|||-fetch_password <file to fetch password from>
336724064|||error fetching password from file
336724065|||error changing AUTO ADMINS MAPPING in security database
336724066|||changing admins mapping to RDB$ADMIN role in security database:
336724067|||invalid parameter for -MAPPING, only SET or DROP is accepted
336724068|||mapping {set|drop}
336724069|||use gsec -? to get help
336724070|||-admin {yes|no}
336724071|||invalid parameter for -ADMIN, only YES or NO is accepted
336724072|||not enough privileges to complete operation
336920577|-901|00000|found unknown switch
336920578|-901|00000|please retry, giving a database name
336920579|-901|00000|Wrong ODS version, expected @1, encountered @2
336920580|-901|00000|Unexpected end of database file.
336920581|||gstat version @1
336920582||| Database "@1"
336920583|||  Database file sequence:
336920584|||File @1 continues as file @2
336920585|||File @1 is the @2 file
336920586||| Analyzing database pages ...
336920587|||    Primary pointer page: @1, Index root page: @2
336920588|||    Data pages: @1, data page slots: @2, average fill: @3
336920589|||    Fill distribution:
336920590|||    Index @1 (@2)
336920591|||	Depth: @1, leaf buckets: @2, nodes: @3
336920592|||	Average data length: @1, total dup: @2, max dup: @3
336920593|||	Fill distribution:
336920594|||    Expected data on page @1
336920595|||    Expected b-tree bucket on page @1 from @2
336920596|||unknown switch "@1"
336920597|||Available switches:
336920598|||    -a      analyze data and index pages
336920599|||    -d      analyze data pages
336920600|||    -h      analyze header page ONLY
336920601|||    -i      analyze index leaf pages
336920602|||    -l      analyze log page
336920603|||    -s      analyze system relations in addition to user tables
336920604|||    -z      display version number
336920605|-901|00000|Can't open database file @1
336920606|-901|00000|Can't read a database page
336920607|-901|00000|System memory exhausted
336920608|||    -u      username
336920609|||    -p      password
336920610|||    -r      analyze average record and version length
336920611|||    -t      tablename <tablename2...> (case sensitive)
336920612|||    -tr     use trusted authentication
336920613|||    -fetch  fetch password from file
336920614|||option -h is incompatible with options -a, -d, -i, -r, -s and -t
336920615|||usage:   gstat [options] <database> or gstat <database> [options]
336920616|||database name was already specified
336920617|||option -t needs a table name
336920618|||option -t got a too long table name @1
336920619|||option -t accepts several table names only if used after <database>
336920620|||table "@1" not found
336920621|||use gstat -? to get help
336920622|||    Primary pages: @1, secondary pages: @2, swept pages: @3
336920623|||    Big record pages: @1
336920624|||    Blobs: @1, total length: @2, blob pages: @3
336920625|||        Level 0: @1, Level 1: @2, Level 2: @3
336920626|||option -e is incompatible with options -a, -d, -h, -i, -r, -s and -t
336920627|||    -e      analyze database encryption
336920628|||Data pages: total @1, encrypted @2, non-crypted @3
336920629|||Index pages: total @1, encrypted @2, non-crypted @3
336920630|||Blob pages: total @1, encrypted @2, non-crypted @3
336920631|||no encrypted database support, only -e and -h can be used
336920632|||    Empty pages: @1, full pages: @2
336920633|||    -role   SQL role name
336920634|||Other pages: total @1, ENCRYPTED @2 (DB problem!), non-crypted @3
336920635|||Gstat execution time @1
336920636|||Gstat completion time @1
336920637|||    Expected page inventory page @1
336920638|||Generator pages: total @1, encrypted @2, non-crypted @3
336920639|||    Table size: @1 bytes
336920640|||        Level @1: @2, total length: @3, blob pages: @4
336920641|||    -sch    schemaname <schemaname2...> (case sensitive)
336920642|||option -sch needs a schema name
336920643|||option -sch got a too long schema name @1
336920644|||    -ts     tablespacename <tablespacename2...> (case sensitive)
336920645|||option -ts accepts several tablespace names only if used after <database>
336920646|||tablespace @1 not found
336920647|||option -ts got a too long tablespace name @1
336920648|||found ambiguity between the object name and the database name for option -@1
336986113|-901|00000|Wrong value for access mode
336986114|-901|00000|Wrong value for write mode
336986115|-901|00000|Wrong value for reserve space
336986116|-901|00000|Unknown tag (@1) in info_svr_db_info block after isc_svc_query()
336986117|-901|00000|Unknown tag (@1) in isc_svc_query() results
336986118|-901|00000|Unknown switch "@1"
336986119|||Service Manager Version
336986120|||Server version
336986121|||Server implementation
336986122|||Path to firebird.msg
336986123|||Server root
336986124|||Path to lock files
336986125|||Security database
336986126|||Databases
336986127|||   Database in use
336986128|||   Number of attachments
336986129|||   Number of databases
336986130|||Information truncated
336986131|||Usage: fbsvcmgr manager-name switches...
336986132|||Manager-name should be service_mgr, may be prefixed with host name
336986133|||according to common rules (host:service_mgr, \\host\service_mgr).
336986134|||Switches exactly match SPB tags, used in abbreviated form.
336986135|||Remove isc_, spb_ and svc_ parts of tag and you will get the switch.
336986136|||For example: isc_action_svc_backup is specified as action_backup,
336986137|||             isc_spb_dbname => dbname,
336986138|||             isc_info_svc_implementation => info_implementation,
336986139|||             isc_spb_prp_db_online => prp_db_online and so on.
336986140|||You may specify single action or multiple info items when calling fbsvcmgr once.
336986141|||Full command line samples:
336986142|||fbsvcmgr service_mgr user sysdba password masterkey action_db_stats dbname employee sts_hdr_pages
336986143|||  (will list header info in database employee on local machine)
336986144|||fbsvcmgr yourserver:service_mgr user sysdba password masterkey info_server_version info_svr_db_info
336986145|||  (will show firebird version and databases usage on yourserver)
336986146|||Transaction in limbo
336986147|||Multidatabase transaction in limbo
336986148|||Host Site
336986149|||Transaction
336986150|||has been prepared
336986151|||has been committed
336986152|||has been rolled back
336986153|||is not available
336986154|||Remote Site
336986155|||Database Path
336986156|||Automated recovery would commit this transaction
336986157|||Automated recovery would rollback this transaction
336986158|||No idea should it be commited or rolled back
336986159|-901|00000|Wrong value for shutdown mode
336986160|-901|00000|could not open file @1
336986161|-901|00000|could not read file @1
336986162|-901|00000|empty file @1
336986163|||Firebird Services Manager version @1
336986164|-901|00000|Invalid or missing parameter for switch @1
336986165|||To get full list of known services run with -? switch
336986166|||Attaching to services manager:
336986167|||Information requests:
336986168|||Actions:
336986169|||Server capabilities:
336986170|-901|00000|Unknown tag (@1) in isc_info_svc_limbo_trans block after isc_svc_query()
336986171|-901|00000|Unknown tag (@1) in isc_spb_tra_state block after isc_svc_query()
336986172|-901|00000|Unknown tag (@1) in isc_spb_tra_advise block after isc_svc_query()
336986173|-901|00000|Wrong value for replica mode
337051649|-901|00000|Switches trusted_user and trusted_role are not supported from command line
337117185|||ERROR: 
337117186|||Physical Backup Manager    Copyright (C) 2004 Firebird development team
337117187|||  Original idea is of Sean Leyne <sean@@broadviewsoftware.com>
337117188|||  Designed and implemented by Nickolay Samofatov <skidder@@bssys.com>
337117189|||  This work was funded through a grant from BroadView Software, Inc.\n
337117190|||Usage: nbackup <options>
337117191|||exclusive options are:
337117192|||  -L(OCK) <database>                     Lock database for filesystem copy
337117193|||  -UN(LOCK) <database>                   Unlock previously locked database
337117194|||  -F(IXUP) <database>                    Fixup database after filesystem copy
337117195|||  -B(ACKUP) <level>|<GUID> <db> [<file>] Create incremental backup
337117196|||  -R(ESTORE) <db> [<file0> [<file1>...]] Restore incremental backup
337117197|||  -U(SER) <user>                         User name
337117198|||  -P(ASSWORD) <password>                 Password
337117199|||  -FETCH_PASSWORD <file>                 Fetch password from file
337117200|||  -NOD(BTRIGGERS)                        Do not run database triggers
337117201|||  -S(IZE)                                Print database size in pages after lock
337117202|||  -Z                                     Print program version
337117203|||Notes:
337117204|||  <database> may specify database alias.
337117205|||  Incremental backups of multi-file databases are not supported yet.
337117206|||  "stdout" may be used as a value of <filename> for -B option.
337117207|||PROBLEM ON "@1".
337117208|||general options are:
337117209|||switches can be abbreviated to the unparenthesized characters
337117210|||  Option -S(IZE) only is valid together with -L(OCK).
337117211|||  For historical reasons, -N is equivalent to -UN(LOCK)
337117212|||  and -T is equivalent to -NOD(BTRIGGERS).
337117213|-901|00000|Missing parameter for switch @1
337117214|-901|00000|Only one of -LOCK, -UNLOCK, -FIXUP, -BACKUP or -RESTORE should be specified
337117215|-901|00000|Unrecognized parameter @1
337117216|-901|00000|Unknown switch @1
337117217|-901|00000|Fetch password can't be used in service mode
337117218|-901|00000|Error working with password file "@1"
337117219|-901|00000|Switch -SIZE can be used only with -LOCK
337117220|-901|00000|None of -LOCK, -UNLOCK, -FIXUP, -BACKUP or -RESTORE specified
337117221|||Failure: 
337117222|||Enter name of the backup file of level @1 ("." - do not restore further):
337117223|-901|00000|IO error reading file: @1
337117224|-901|00000|IO error writing file: @1
337117225|-901|00000|IO error seeking file: @1
337117226|-901|00000|Error opening database file: @1
337117227|-901|00000|Error in posix_fadvise(@1) for database @2
337117228|-901|00000|Error creating database file: @1
337117229|-901|00000|Error opening backup file: @1
337117230|-901|00000|Error creating backup file: @1
337117231|-901|00000|Unexpected end of database file @1
337117232|-901|00000|Database @1 is not in state (@2) to be safely fixed up
337117233|-901|00000|Database error
337117234|-901|00000|Username or password is too long
337117235|-901|00000|Cannot find record for database "@1" backup level @2 in the backup history
337117236|-901|00000|Internal error. History query returned null SCN or GUID
337117237|-901|00000|Unexpected end of file when reading header of database file "@1" (stage @2)
337117238|-901|00000|Internal error. Database file is not locked. Flags are @1
337117239|-901|00000|Internal error. Cannot get backup guid clumplet
337117240|-901|00000|Internal error. Database page @1 had been changed during backup (page SCN=@2, backup SCN=@3)
337117241|-901|00000|Database file size is not a multiple of page size
337117242|-901|00000|Level 0 backup is not restored
337117243|-901|00000|Unexpected end of file when reading header of backup file: @1
337117244|-901|00000|Invalid incremental backup file: @1
337117245|-901|00000|Unsupported version @1 of incremental backup file: @2
337117246|-901|00000|Invalid level @1 of incremental backup file: @2, expected @3
337117247|-901|00000|Wrong order of backup files or invalid incremental backup file detected, file: @1
337117248|-901|00000|Unexpected end of backup file: @1
337117249|-901|00000|Error creating database file: @1 via copying from: @2
337117250|-901|00000|Unexpected end of file when reading header of restored database file (stage @1)
337117251|-901|00000|Cannot get backup guid clumplet from L0 backup
337117252|||Physical Backup Manager version @1
337117253|||Enter name of the backup file of level @1 ("." - do not restore further):
337117254|||  -D(IRECT) <ON | OFF>                   Use or not direct I/O when backing up database
337117255|-901|00000|Wrong parameter @1 for switch -D, need ON or OFF
337117256|||special options are:
337117257|-901|08006|Terminated due to user request
337117258|||  -DE(COMPRESS) <command>                Command to extract archives during restore
337117259|-901|54023|Too complex decompress command (> @1 arguments)
337117260|||  -RO(LE) <role>                         SQL role name
337117261|-901|00000|Cannot find record for database "@1" backup GUID @2 in the backup history
337117262|||  -I(NPLACE)                             Restore incremental backup(s) to existing database
337117263|||  -INPLACE option could corrupt the database that has changed since previous restore.
337117264|||  -SEQ(UENCE)                            Preserve original replication sequence
337117265|-901|00000|Switch -SEQ(UENCE) can be used only with -FIXUP or -RESTORE
337117266|||  -CLEAN_HIST(ORY)                       Clean old records from backup history
337117267|||  -K(EEP) <N> <(R)OWS | (D)AYS>          How many recent rows (or days back from today) should be kept in the history
337117268|-901|00000|Wrong parameter value for switch @1
337117269|-901|00000|Switch -CLEAN_HISTORY can be used only with -BACKUP
337117270|-901|00000|-KEEP can be used only with -CLEAN_HISTORY
337117271|-901|00000|-KEEP is required with -CLEAN_HISTORY
337117272|-901|00000|-KEEP can be used one time only
337117273|||Enter name of the incremental backup file ("." - do not restore further):
337117274|-901|00000|No backup file provided for incremental restore
337182721|||Firebird Trace Manager version @1
337182722|||ERROR: 
337182723|||Firebird Trace Manager.
337182724|||Usage: fbtracemgr <action> [<parameters>]
337182725|||Actions:
337182726|||  -STA[RT]                              Start trace session
337182727|||  -STO[P]                               Stop trace session
337182728|||  -SU[SPEND]                            Suspend trace session
337182729|||  -R[ESUME]                             Resume trace session
337182730|||  -L[IST]                               List existing trace sessions
337182731|||  -Z                                    Show program version
337182732|||Action parameters:
337182733|||  -N[AME]    <string>                   Session name
337182734|||  -I[D]      <number>                   Session ID
337182735|||  -C[ONFIG]  <string>                   Trace configuration file name
337182736|||Connection parameters:
337182737|||  -SE[RVICE]  <string>                  Service name
337182738|||  -U[SER]     <string>                  User name
337182739|||  -P[ASSWORD] <string>                  Password
337182740|||  -FE[TCH]    <string>                  Fetch password from file
337182741|||  -T[RUSTED]  <string>                  Force trusted authentication
337182742|||Examples:
337182743|||  fbtracemgr -SE remote_host:service_mgr -USER SYSDBA -PASS masterkey -LIST
337182744|||  fbtracemgr -SE service_mgr -START -NAME my_trace -CONFIG my_cfg.txt
337182745|||  fbtracemgr -SE service_mgr -SUSPEND -ID 2
337182746|||  fbtracemgr -SE service_mgr -RESUME -ID 2
337182747|||  fbtracemgr -SE service_mgr -STOP -ID 4
337182748|||Notes:
337182749|||  Press CTRL+C to stop interactive trace session
337182750|-901|00000|conflicting actions "@1" and "@2" found
337182751|-901|00000|action switch not found
337182752|-901|00000|switch "@1" must be set only once
337182753|-901|00000|value for switch "@1" is missing
337182754|-901|00000|invalid value ("@1") for switch "@2"
337182755|-901|00000|unknown switch "@1" encountered
337182756|-901|00000|switch "@1" can be used by service only
337182757|-901|00000|switch "@1" can be used by interactive user only
337182758|-901|00000|mandatory parameter "@1" for switch "@2" is missing
337182759|-901|00000|parameter "@1" is incompatible with action "@2"
337182760|-901|00000|mandatory switch "@1" is missing
337182761|||  -P[LUGINS]  <string list>             Plugins list for use with trace session; valid list separators: <tab>, <comma>, <semicolon>
337182762|||  fbtracemgr -SE service_mgr -START -NAME my_trace -CONFIG my_cfg.txt -PLUGINS fbtrace,custom_plugin

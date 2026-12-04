SET SERVEROUTPUT ON SIZE UNLIMITED;
SET FEEDBACK OFF;
SET VERIFY OFF;

----------------------------------------------------------------
-- CONFIGURATION: CHANGE THESE THREE VALUES
----------------------------------------------------------------

DEFINE DB_LINK_NAME = DBLINK
DEFINE SOURCE_SCHEMA = OWNER
DEFINE TARGET_SCHEMA = OWNER

DECLARE

    v_db_link       VARCHAR2(4000) := UPPER(TRIM('&DB_LINK_NAME'));
    v_source_schema VARCHAR2(128)  := UPPER(TRIM('&SOURCE_SCHEMA'));
    v_target_schema VARCHAR2(128)  := UPPER(TRIM('&TARGET_SCHEMA'));

    v_sql VARCHAR2(32767);
    v_ddl VARCHAR2(4000);

    v_add_count      NUMBER := 0;
    v_mod_count      NUMBER := 0;
    v_warn_count     NUMBER := 0;
    v_missing_tables NUMBER := 0;
    v_target_tables  NUMBER := 0;

    ----------------------------------------------------------------
    -- Quote identifiers
    ----------------------------------------------------------------

    FUNCTION qname(p_name VARCHAR2)
    RETURN VARCHAR2
    IS
    BEGIN
        RETURN '"' || REPLACE(p_name, '"', '""') || '"';
    END qname;

    ----------------------------------------------------------------
    -- Generate datatype definition
    ----------------------------------------------------------------

    FUNCTION get_datatype(
        p_type          VARCHAR2,
        p_length        NUMBER,
        p_char_length   NUMBER,
        p_char_used     VARCHAR2,
        p_precision     NUMBER,
        p_scale         NUMBER
    ) RETURN VARCHAR2
    IS
    BEGIN

        IF p_type IN ('VARCHAR2', 'CHAR') THEN

            IF p_char_used = 'C' THEN
                RETURN p_type || '(' ||
                       p_char_length || ' CHAR)';
            ELSE
                RETURN p_type || '(' ||
                       p_length || ' BYTE)';
            END IF;

        ELSIF p_type IN ('NVARCHAR2', 'NCHAR') THEN

            RETURN p_type || '(' || p_char_length || ')';

        ELSIF p_type = 'NUMBER' THEN

            IF p_precision IS NOT NULL THEN

                RETURN 'NUMBER(' || p_precision ||
                    CASE
                        WHEN p_scale IS NOT NULL
                        THEN ',' || p_scale
                    END || ')';

            ELSE
                RETURN 'NUMBER';
            END IF;

        ELSIF p_type = 'RAW' THEN

            RETURN 'RAW(' || p_length || ')';

        ELSIF p_type = 'FLOAT' THEN

            IF p_precision IS NOT NULL THEN
                RETURN 'FLOAT(' || p_precision || ')';
            ELSE
                RETURN 'FLOAT';
            END IF;

        ELSE

            RETURN p_type;

        END IF;

    END get_datatype;


BEGIN

    ----------------------------------------------------------------
    -- VALIDATE PARAMETERS
    ----------------------------------------------------------------

    v_db_link := DBMS_ASSERT.QUALIFIED_SQL_NAME(
        v_db_link
    );

    v_source_schema := DBMS_ASSERT.SCHEMA_NAME(
        v_source_schema
    );

    v_target_schema := DBMS_ASSERT.SIMPLE_SQL_NAME(
        v_target_schema
    );

    ----------------------------------------------------------------
    -- BUILD DYNAMIC SQL
    ----------------------------------------------------------------

    v_sql :=
    'WITH
     st AS (
         SELECT table_name
         FROM all_tables
         WHERE owner = :1
     ),

     tt AS (
         SELECT table_name
         FROM all_tables@' || v_db_link || '
         WHERE owner = :2
     ),

     s AS (
         SELECT
             c.table_name,
             c.column_name,
             c.data_type,
             c.data_length,
             c.char_length,
             c.char_used,
             c.data_precision,
             c.data_scale
         FROM all_tab_columns c
         JOIN st
           ON st.table_name = c.table_name
         WHERE c.owner = :3
     ),

     t AS (
         SELECT
             c.table_name,
             c.column_name,
             c.data_type,
             c.data_length,
             c.char_length,
             c.char_used,
             c.data_precision,
             c.data_scale
         FROM all_tab_columns@' || v_db_link || ' c
         JOIN tt
           ON tt.table_name = c.table_name
         WHERE c.owner = :4
     )

     SELECT
         NVL(s.table_name,t.table_name) table_name,

         s.table_name src_table_name,
         t.table_name tgt_table_name,

         s.column_name src_column,
         t.column_name tgt_column,

         s.data_type src_type,
         s.data_length src_length,
         s.char_length src_char_length,
         s.char_used src_char_used,
         s.data_precision src_precision,
         s.data_scale src_scale,

         t.data_type tgt_type,
         t.data_length tgt_length,
         t.char_length tgt_char_length,
         t.char_used tgt_char_used,
         t.data_precision tgt_precision,
         t.data_scale tgt_scale,

         st.table_name source_table_exists,
         tt.table_name target_table_exists

     FROM s

     FULL OUTER JOIN t
       ON s.table_name = t.table_name
      AND s.column_name = t.column_name

     LEFT JOIN st
       ON st.table_name = NVL(s.table_name,t.table_name)

     LEFT JOIN tt
       ON tt.table_name = NVL(s.table_name,t.table_name)

     WHERE s.column_name IS NULL
        OR t.column_name IS NULL
        OR s.data_type <> t.data_type
        OR NVL(s.data_length,-1) <> NVL(t.data_length,-1)
        OR NVL(s.char_length,-1) <> NVL(t.char_length,-1)
        OR NVL(s.char_used,''-'') <> NVL(t.char_used,''-'')
        OR NVL(s.data_precision,-1) <> NVL(t.data_precision,-1)
        OR NVL(s.data_scale,-1) <> NVL(t.data_scale,-1)

     ORDER BY
         NVL(s.table_name,t.table_name),
         NVL(s.column_name,t.column_name)';


    ----------------------------------------------------------------
    -- REPORT HEADER
    ----------------------------------------------------------------

    DBMS_OUTPUT.PUT_LINE(CHR(10));

    DBMS_OUTPUT.PUT_LINE(
        '-- ==============================================='
    );

    DBMS_OUTPUT.PUT_LINE(
        '-- ORACLE DATABASE SCHEMA COMPARISON'
    );

    DBMS_OUTPUT.PUT_LINE(
        '-- SOURCE SCHEMA : ' || v_source_schema
    );

    DBMS_OUTPUT.PUT_LINE(
        '-- TARGET SCHEMA : ' || v_target_schema
    );

    DBMS_OUTPUT.PUT_LINE(
        '-- DATABASE LINK : ' || v_db_link
    );

    DBMS_OUTPUT.PUT_LINE(
        '-- ==============================================='
    );


    ----------------------------------------------------------------
    -- DYNAMIC CURSOR
    ----------------------------------------------------------------

    DECLARE

        TYPE ref_cursor IS REF CURSOR;

        c_data ref_cursor;

        TYPE rec_type IS RECORD (

            table_name          VARCHAR2(128),

            src_table_name      VARCHAR2(128),
            tgt_table_name      VARCHAR2(128),

            src_column          VARCHAR2(128),
            tgt_column          VARCHAR2(128),

            src_type            VARCHAR2(128),
            src_length          NUMBER,
            src_char_length     NUMBER,
            src_char_used       VARCHAR2(1),
            src_precision       NUMBER,
            src_scale           NUMBER,

            tgt_type            VARCHAR2(128),
            tgt_length          NUMBER,
            tgt_char_length     NUMBER,
            tgt_char_used       VARCHAR2(1),
            tgt_precision       NUMBER,
            tgt_scale           NUMBER,

            source_table_exists VARCHAR2(128),
            target_table_exists VARCHAR2(128)

        );

        r rec_type;

    BEGIN

        OPEN c_data FOR v_sql USING
            v_source_schema,
            v_target_schema,
            v_source_schema,
            v_target_schema;

        LOOP

            FETCH c_data INTO r;

            EXIT WHEN c_data%NOTFOUND;


            --------------------------------------------------------
            -- TABLE MISSING IN TARGET
            --------------------------------------------------------

            IF r.source_table_exists IS NOT NULL
               AND r.target_table_exists IS NULL THEN

                DBMS_OUTPUT.PUT_LINE(
                    CHR(10) ||
                    '-- MISSING TABLE IN TARGET: ' ||
                    qname(v_target_schema) || '.' ||
                    qname(r.table_name)
                );

                DBMS_OUTPUT.PUT_LINE(
                    '-- CREATE TABLE DDL NOT GENERATED'
                );

                v_missing_tables := v_missing_tables + 1;


            --------------------------------------------------------
            -- TABLE EXISTS ONLY IN TARGET
            --------------------------------------------------------

            ELSIF r.source_table_exists IS NULL
              AND r.target_table_exists IS NOT NULL THEN

                DBMS_OUTPUT.PUT_LINE(
                    CHR(10) ||
                    '-- TABLE EXISTS ONLY IN TARGET: ' ||
                    qname(r.table_name)
                );

                v_target_tables := v_target_tables + 1;


            --------------------------------------------------------
            -- BOTH TABLES EXIST
            --------------------------------------------------------

            ELSE

                ----------------------------------------------------
                -- MISSING COLUMN IN TARGET
                ----------------------------------------------------

                IF r.src_type IS NOT NULL
                   AND r.tgt_type IS NULL THEN

                    v_ddl :=
                        'ALTER TABLE ' ||
                        qname(v_target_schema) || '.' ||
                        qname(r.table_name) ||
                        ' ADD (' ||
                        qname(r.src_column) || ' ' ||

                        get_datatype(
                            r.src_type,
                            r.src_length,
                            r.src_char_length,
                            r.src_char_used,
                            r.src_precision,
                            r.src_scale
                        ) || ');';

                    DBMS_OUTPUT.PUT_LINE(
                        CHR(10) || v_ddl
                    );

                    v_add_count := v_add_count + 1;


                ----------------------------------------------------
                -- DATATYPE MISMATCH
                ----------------------------------------------------

                ELSIF r.src_type IS NOT NULL
                  AND r.tgt_type IS NOT NULL THEN

                    v_ddl :=
                        'ALTER TABLE ' ||
                        qname(v_target_schema) || '.' ||
                        qname(r.table_name) ||
                        ' MODIFY (' ||
                        qname(r.src_column) || ' ' ||

                        get_datatype(
                            r.src_type,
                            r.src_length,
                            r.src_char_length,
                            r.src_char_used,
                            r.src_precision,
                            r.src_scale
                        ) || ');';

                    DBMS_OUTPUT.PUT_LINE(
                        CHR(10) || v_ddl
                    );

                    v_mod_count := v_mod_count + 1;


                ----------------------------------------------------
                -- COLUMN EXISTS ONLY IN TARGET
                ----------------------------------------------------

                ELSIF r.src_type IS NULL
                  AND r.tgt_type IS NOT NULL THEN

                    DBMS_OUTPUT.PUT_LINE(
                        CHR(10) ||
                        '-- TARGET ONLY COLUMN: ' ||
                        r.table_name || '.' || r.tgt_column
                    );

                    v_warn_count := v_warn_count + 1;

                END IF;

            END IF;

        END LOOP;

        CLOSE c_data;

    END;


    ----------------------------------------------------------------
    -- SUMMARY
    ----------------------------------------------------------------

    DBMS_OUTPUT.PUT_LINE(CHR(10));

    DBMS_OUTPUT.PUT_LINE(
        '-- ==============================================='
    );

    DBMS_OUTPUT.PUT_LINE('-- COMPARISON SUMMARY');

    DBMS_OUTPUT.PUT_LINE(
        '-- MISSING TABLES IN TARGET : ' || v_missing_tables
    );

    DBMS_OUTPUT.PUT_LINE(
        '-- TABLES ONLY IN TARGET    : ' || v_target_tables
    );

    DBMS_OUTPUT.PUT_LINE(
        '-- MISSING COLUMNS IN TARGET: ' || v_add_count
    );

    DBMS_OUTPUT.PUT_LINE(
        '-- DATATYPE MISMATCHES      : ' || v_mod_count
    );

    DBMS_OUTPUT.PUT_LINE(
        '-- TARGET ONLY COLUMNS      : ' || v_warn_count
    );

    DBMS_OUTPUT.PUT_LINE(
        '-- ==============================================='
    );

    DBMS_OUTPUT.PUT_LINE(
        '-- DDL GENERATION COMPLETED'
    );


EXCEPTION

    WHEN OTHERS THEN

        DBMS_OUTPUT.PUT_LINE(
            'ERROR: ' || SQLERRM
        );

        RAISE;

END;
/

SET FEEDBACK ON;
SET VERIFY ON;

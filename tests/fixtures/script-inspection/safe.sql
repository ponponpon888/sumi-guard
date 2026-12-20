-- DROP TABLE in a comment
SELECT 'DROP TABLE x';
DELETE FROM synthetic_table WHERE id = 1;
CREATE TABLE IF NOT EXISTS t (id int);

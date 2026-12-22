SELECT m.id, m.session_id, substr(m.body,1,240)
FROM search JOIN message m ON m.id=search.rowid
JOIN session s ON s.id=m.session_id
WHERE search MATCH :query AND s.project_id=:project
ORDER BY rank, m.id DESC LIMIT 50;

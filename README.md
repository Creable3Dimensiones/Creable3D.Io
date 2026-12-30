# CREABLE — Tracker de Lectura

Aplicación web progresiva para registrar lecturas, metas, sesiones, estadísticas y actividades sociales.

## Funciones recientes

- Historial local y sincronizado de las sesiones del cronómetro, con estadísticas de 7, 30, 90 y 365 días.
- Instalación como app desde Configuración y controles de accesibilidad.
- Estado visible de sincronización, con guardado local mientras no hay conexión.
- Recordatorios push diarios y avisos cuando comentan una reseña o publicación propia.
- Clubes privados con códigos de usuario, invitaciones que requieren aceptación, progreso compartido y comentarios.

## Configuración de Supabase

1. Aplicá `20261231000000_reading_clubs_and_push.sql` desde el SQL Editor de Supabase después de las migraciones existentes de perfiles públicos y comentarios sociales.
2. En Supabase, creá un Access Token desde [Account → Access Tokens](https://supabase.com/dashboard/account/tokens). En GitHub, abrí **Settings → Secrets and variables → Actions → New repository secret** y guardalo con el nombre `SUPABASE_ACCESS_TOKEN`. No lo compartas ni lo agregues al código.
3. En GitHub, abrí la pestaña **Actions** y ejecutá **Deploy Supabase Edge Functions**. En la primera ejecución, marcá `generate_vapid_keys` para crear y guardar las claves push automáticamente; en ejecuciones posteriores dejalo desmarcado para no rotarlas. La acción despliega `push-config` y `push-worker`.
4. En Supabase, habilitá las extensiones `pg_cron` y `pg_net`, y abrí **Database → Vault**. Desde **Settings → API Keys**, copiá la secret key predeterminada (o la antigua `service_role` si tu proyecto todavía usa las claves heredadas). En Vault guardá dos secretos con estos nombres exactos:
   - `creable_project_url`: `https://wrbtrawsknlcztimnybz.supabase.co`
   - `creable_service_role_key`: la secret key copiada

   No pongas esa clave en el código, en el navegador ni en un chat. La función `push-worker` valida que el `apikey` entrante coincida con esta clave.

5. Desde SQL Editor, programá `push-worker` cada minuto (ejecutá esto una sola vez):

   ```sql
   select cron.schedule(
       'creable-push-worker',
       '* * * * *',
       $job$
       select net.http_post(
           url := (select decrypted_secret from vault.decrypted_secrets where name = 'creable_project_url')
               || '/functions/v1/push-worker',
           headers := jsonb_build_object(
               'apikey', (select decrypted_secret from vault.decrypted_secrets where name = 'creable_service_role_key'),
               'Content-Type', 'application/json'
           ),
           body := '{}'::jsonb
       );
       $job$
   );
   ```

Las notificaciones requieren HTTPS (localhost también sirve para desarrollo), permiso del navegador y una suscripción push. En iPhone/iPad se debe instalar CREABLE en la pantalla de inicio; las notificaciones web requieren una versión de iOS compatible. El recordatorio usa la zona horaria del dispositivo al guardar la preferencia.

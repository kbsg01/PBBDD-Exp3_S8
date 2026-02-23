/* ============================================================
  EXP3 - S8 - Programación de Bases de Datos
    - Karla Santibáñez Gutiérrez

  -- Prerrequisitos:
    -- 1. Crear usuario PRY2206_PRUEBA3 y crear una nueva conexión con ese usuario.
    -- 2. Con usuario PRY2206_PRUEBA3, ejecutar el script anexo (Script_prueba3_FC.sql)
       que crea y puebla tablas del caso.
============================================================ */

SET SERVEROUTPUT ON;
ALTER SESSION SET NLS_DATE_FORMAT = 'DD/MM/YYYY';

/* -------------------------------------------------------------------------
   0) Carga del modelo y datos (anexo)
   - Crea tablas, PK/FK, secuencias, y poblamiento del caso Hotel.
---------------------------------------------------------------------------*/
@Script_prueba3_FC.sql


/* -------------------------------------------------------------------------
   CASO 1
   Trigger: mantiene TOTAL_CONSUMOS ante INSERT/UPDATE/DELETE en CONSUMO.

   Regla de negocio (según enunciado):
   - INSERT  : suma NEW.monto al total del huésped.
   - DELETE  : resta OLD.monto al total del huésped.
   - UPDATE  : ajusta diferencia (o mueve monto si cambia id_huesped).

   Tablas involucradas (según Script_prueba3_FC.sql):
   - CONSUMO(id_consumo, id_reserva, id_huesped, monto)
   - TOTAL_CONSUMOS(id_huesped, monto_consumos)
---------------------------------------------------------------------------*/

CREATE OR REPLACE TRIGGER trg_total_consumos
AFTER INSERT OR UPDATE OR DELETE ON consumo
FOR EACH ROW
DECLARE
  /* No se asume que exista siempre fila en TOTAL_CONSUMOS para el huésped */
BEGIN
  /* -----------------------
     Caso INSERT
  ------------------------*/
  IF INSERTING THEN
    /* Intenta actualizar; si no existe fila, se inserta. */
    UPDATE total_consumos
       SET monto_consumos = monto_consumos + :NEW.monto
     WHERE id_huesped = :NEW.id_huesped;

    IF SQL%ROWCOUNT = 0 THEN
      INSERT INTO total_consumos (id_huesped, monto_consumos)
      VALUES (:NEW.id_huesped, :NEW.monto);
    END IF;

  /* -----------------------
     Caso DELETE
  ------------------------*/
  ELSIF DELETING THEN
    /* Si no existe, no se cae el trigger; solo no actualiza. */
    UPDATE total_consumos
       SET monto_consumos = monto_consumos - :OLD.monto
     WHERE id_huesped = :OLD.id_huesped;

  /* -----------------------
     Caso UPDATE
  ------------------------*/
  ELSIF UPDATING THEN
    /* Si cambió el huésped, se resta al anterior y se suma al nuevo. */
    IF NVL(:OLD.id_huesped, -1) <> NVL(:NEW.id_huesped, -1) THEN

      UPDATE total_consumos
         SET monto_consumos = monto_consumos - :OLD.monto
       WHERE id_huesped = :OLD.id_huesped;

      UPDATE total_consumos
         SET monto_consumos = monto_consumos + :NEW.monto
       WHERE id_huesped = :NEW.id_huesped;

      IF SQL%ROWCOUNT = 0 THEN
        INSERT INTO total_consumos (id_huesped, monto_consumos)
        VALUES (:NEW.id_huesped, :NEW.monto);
      END IF;

    ELSE
      /* Mismo huésped: se ajusta por diferencia de monto */
      UPDATE total_consumos
         SET monto_consumos = monto_consumos + (:NEW.monto - :OLD.monto)
       WHERE id_huesped = :NEW.id_huesped;

      IF SQL%ROWCOUNT = 0 THEN
        /* Caso borde: no existía fila en total_consumos */
        INSERT INTO total_consumos (id_huesped, monto_consumos)
        VALUES (:NEW.id_huesped, :NEW.monto);
      END IF;
    END IF;

  END IF;

EXCEPTION
  WHEN OTHERS THEN
    /* En caso 1 no pidieron registrar en REG_ERRORES.
       Se relanza para no ocultar inconsistencias. */
    RAISE;
END;
/
SHOW ERRORS;


/* -------------------------------------------------------------------------
   PRUEBA CASO 1 (según enunciado)

   Operaciones:
   - Insertar nuevo consumo con id siguiente a la última ingresada:
       huésped 340006, reserva 1587, monto 150
   - Eliminar consumo id 11473
   - Actualizar a 95 el monto del consumo id 10688

   Nota:
   - Se usa MAX(id_consumo)+1 para asegurar "siguiente a la última".
---------------------------------------------------------------------------*/
DECLARE
  v_next_id consumo.id_consumo%TYPE;
BEGIN
  DBMS_OUTPUT.PUT_LINE('--- ANTES (tabla TOTAL_CONSUMOS para huespedes relevantes) ---');
  FOR r IN (
    SELECT id_huesped, monto_consumos
      FROM total_consumos
     WHERE id_huesped IN (340003, 340004, 340006, 340008, 340009)
     ORDER BY id_huesped
  ) LOOP
    DBMS_OUTPUT.PUT_LINE('Huesped '||r.id_huesped||' => '||r.monto_consumos);
  END LOOP;

  /* 1) Insert: id siguiente al máximo */
  SELECT NVL(MAX(id_consumo),0) + 1
    INTO v_next_id
    FROM consumo;

  INSERT INTO consumo (id_consumo, id_reserva, id_huesped, monto)
  VALUES (v_next_id, 1587, 340006, 150);

  /* 2) Delete */
  DELETE FROM consumo
   WHERE id_consumo = 11473;

  /* 3) Update */
  UPDATE consumo
     SET monto = 95
   WHERE id_consumo = 10688;

  COMMIT;

  DBMS_OUTPUT.PUT_LINE('--- DESPUES (tabla TOTAL_CONSUMOS para huespedes relevantes) ---');
  FOR r IN (
    SELECT id_huesped, monto_consumos
      FROM total_consumos
     WHERE id_huesped IN (340003, 340004, 340006, 340008, 340009)
     ORDER BY id_huesped
  ) LOOP
    DBMS_OUTPUT.PUT_LINE('Huesped '||r.id_huesped||' => '||r.monto_consumos);
  END LOOP;

END;
/
-- Ver detalle consumos relevantes:
SELECT * FROM consumo WHERE id_huesped IN (340003,340004,340006,340008,340009) ORDER BY id_huesped, id_consumo;
SELECT * FROM total_consumos WHERE id_huesped IN (340003,340004,340006,340008,340009) ORDER BY id_huesped;

/* -------------------------------------------------------------------------
   CASO 2
   Reingeniería proceso de cobranza:
   - PACKAGE: función monto tours (USD) por huésped.
   - FUNCIONES:
       (1) fn_agencia_huesped: retorna agencia, registra errores en REG_ERRORES,
           usa SQ_ERROR, y al error retorna "NO REGISTRA AGENCIA".
       (2) fn_consumos_huesped: monto consumos (USD) desde TOTAL_CONSUMOS.
   - PROCEDIMIENTO PRINCIPAL:
       sp_generar_detalle_diario_huespedes(p_fecha_proceso, p_valor_dolar)
       * procesa huéspedes cuya salida es p_fecha_proceso
         (salida = TRUNC(ingreso) + estadia)
       * limpia tablas resultado y errores
       * inserta en DETALLE_DIARIO_HUESPEDES en pesos chilenos ($),
         redondeando a enteros.

   Reglas claves implementadas:
   - Cálculos en USD.
   - Valor por persona: $35.000 CLP por persona -> se convierte a USD con p_valor_dolar.
   - Descuento agencia: SOLO si agencia = "Viajes Alberti" => 12% del acumulado
     (alojamiento + consumos + valor_personas). No aplica a otras agencias.
   - Descuento consumos: según TRAMOS_CONSUMOS (pct por tramo), aplicado a "consumos".
   - Conversión final a CLP: ROUND(monto_usd * p_valor_dolar).
---------------------------------------------------------------------------*/


/* ==========================
   2.1 PACKAGE (TOURS)
========================== */
CREATE OR REPLACE PACKAGE pkg_cobranza_hotel AS
  /* Variable opcional solicitada */
  g_monto_tours_usd NUMBER;

  /* Retorna monto tours (USD) del huésped. Si no tiene tours => 0 */
  FUNCTION fn_monto_tours_usd(p_id_huesped IN huesped.id_huesped%TYPE)
    RETURN NUMBER;
END pkg_cobranza_hotel;
/
SHOW ERRORS;

CREATE OR REPLACE PACKAGE BODY pkg_cobranza_hotel AS
  FUNCTION fn_monto_tours_usd(p_id_huesped IN huesped.id_huesped%TYPE)
    RETURN NUMBER
  IS
    v_monto NUMBER := 0;
  BEGIN
    /* ------------------------------------------------------------
       Suma tours tomados por el huésped.
       Tablas:
       - HUESPED_TOUR(id_huesped, id_tour, num_personas, ...)
       - TOUR(id_tour, valor_tour, ...)
       Regla:
       - Se cobra valor_tour * num_personas por cada registro.
    -------------------------------------------------------------*/
    SELECT NVL(SUM(t.valor_tour * NVL(ht.num_personas,1)), 0)
      INTO v_monto
      FROM huesped_tour ht
      JOIN tour t ON t.id_tour = ht.id_tour
     WHERE ht.id_huesped = p_id_huesped;

    g_monto_tours_usd := v_monto;
    RETURN v_monto;

  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      g_monto_tours_usd := 0;
      RETURN 0;
    WHEN OTHERS THEN
      /* Para tours no se pidió registrar en REG_ERRORES explícitamente,
         así que devolvemos 0 para no cortar el proceso principal. */
      g_monto_tours_usd := 0;
      RETURN 0;
  END fn_monto_tours_usd;

END pkg_cobranza_hotel;
/
SHOW ERRORS;


/* ==========================
   2.2 FUNCIONES ALMACENADAS
========================== */

/* 2.2.1 Retorna nombre agencia del huésped
         - Registra errores en REG_ERRORES usando SQ_ERROR
         - Retorna "NO REGISTRA AGENCIA" ante error
*/
CREATE OR REPLACE FUNCTION fn_agencia_huesped(
  p_id_huesped IN huesped.id_huesped%TYPE
) RETURN VARCHAR2
IS
  v_agencia agencia.nom_agencia%TYPE;
  v_subprograma VARCHAR2(100);
  v_error_msg  VARCHAR2(300);
BEGIN
  SELECT a.nom_agencia
    INTO v_agencia
    FROM huesped h
    JOIN agencia a ON a.id_agencia = h.id_agencia
   WHERE h.id_huesped = p_id_huesped;

  RETURN v_agencia;

EXCEPTION
  WHEN OTHERS THEN
    v_subprograma := 'FN_AGENCIA_HUESPED - id_huesped=' || TO_CHAR(p_id_huesped);
    v_error_msg := SUBSTR(SQLERRM, 1, 300);
    
    BEGIN
      INSERT INTO reg_errores (id_error, nomsubprograma, msg_error)
      VALUES (sq_error.NEXTVAL, v_subprograma, v_error_msg);
    EXCEPTION
      WHEN OTHERS THEN NULL; -- En caso de error aquí, no detener función
    END;

    RETURN 'NO REGISTRA AGENCIA';
END;
/
SHOW ERRORS;


/* 2.2.2 Monto consumos (USD) desde TOTAL_CONSUMOS
         - Si no registra consumos => 0
*/
CREATE OR REPLACE FUNCTION fn_consumos_huesped_usd(
  p_id_huesped IN total_consumos.id_huesped%TYPE
) RETURN NUMBER
IS
  v_consumos total_consumos.monto_consumos%TYPE;
BEGIN
  /* ------------------------------------------------------------
     Recupera total ya consolidado por el trigger:
     TOTAL_CONSUMOS.monto_consumos
  -------------------------------------------------------------*/
  SELECT tc.monto_consumos
    INTO v_consumos
    FROM total_consumos tc
   WHERE tc.id_huesped = p_id_huesped;

  RETURN NVL(v_consumos, 0);

EXCEPTION
  WHEN NO_DATA_FOUND THEN
    RETURN 0;
  WHEN OTHERS THEN
    /* No se exigió registrar error aquí, pero es válido si quieres.
       Para no duplicar registros, devolvemos 0. */
    RETURN 0;
END;
/
SHOW ERRORS;


/* ==========================
   2.3 SUBPROGRAMAS ADICIONALES (mejoran eficiencia)
========================== */

/* Retorna % descuento consumos según TRAMOS_CONSUMOS */
CREATE OR REPLACE FUNCTION fn_pct_desc_consumos(
  p_monto_consumos_usd IN NUMBER
) RETURN NUMBER
IS
  v_pct tramos_consumos.pct%TYPE;
BEGIN
  /* ------------------------------------------------------------
     Busca tramo en TRAMOS_CONSUMOS por rango [vmin_tramo, vmax_tramo]
  -------------------------------------------------------------*/
  SELECT t.pct
    INTO v_pct
    FROM tramos_consumos t
   WHERE p_monto_consumos_usd BETWEEN t.vmin_tramo AND t.vmax_tramo;

  RETURN NVL(v_pct, 0);

EXCEPTION
  WHEN NO_DATA_FOUND THEN
    RETURN 0;
  WHEN OTHERS THEN
    RETURN 0;
END;
/
SHOW ERRORS;


/* Retorna cantidad de personas asociadas al huésped.
   * En el modelo entregado no existe un campo explícito "personas de la reserva".
   * Se utiliza HUESPED_TOUR.NUM_PERSONAS como aproximación (MAX).
     - Si no hay registros => 1 persona.
*/
CREATE OR REPLACE FUNCTION fn_num_personas_huesped(
  p_id_huesped IN huesped.id_huesped%TYPE
) RETURN NUMBER
IS
  v_num NUMBER;
BEGIN
  SELECT NVL(MAX(NVL(num_personas,1)), 1)
    INTO v_num
    FROM huesped_tour
   WHERE id_huesped = p_id_huesped;

  RETURN v_num;

EXCEPTION
  WHEN NO_DATA_FOUND THEN
    RETURN 1;
  WHEN OTHERS THEN
    RETURN 1;
END;
/
SHOW ERRORS;


/* ==========================
   2.4 PROCEDIMIENTO PRINCIPAL
========================== */
CREATE OR REPLACE PROCEDURE sp_generar_detalle_diario_huespedes(
  p_fecha_proceso IN DATE,     -- por enunciado: usar 18/08/2021 para pruebas
  p_valor_dolar   IN NUMBER    -- por enunciado: 915
)
IS
  /* Constante del cobro por persona en CLP */
  c_valor_persona_clp CONSTANT NUMBER := 35000;

  /* Variables por huésped */
  v_nombre                VARCHAR2(60);
  v_agencia               VARCHAR2(40);

  v_id_reserva            reserva.id_reserva%TYPE;
  v_estadia               reserva.estadia%TYPE;

  v_alojamiento_usd       NUMBER := 0;
  v_consumos_usd          NUMBER := 0;
  v_tours_usd             NUMBER := 0;
  v_valor_personas_usd    NUMBER := 0;

  v_subtotal_usd          NUMBER := 0;
  v_desc_consumos_usd     NUMBER := 0;
  v_desc_agencia_usd      NUMBER := 0;
  v_total_usd             NUMBER := 0;

  v_pct_desc              NUMBER := 0;
  v_num_personas          NUMBER := 1;
  v_id_huesped           huesped.id_huesped%TYPE; -- para control de errores

  /* Conversión a CLP (enteros) */
  v_alojamiento_clp       NUMBER := 0;
  v_consumos_clp          NUMBER := 0;
  v_tours_clp             NUMBER := 0;
  v_subtotal_clp          NUMBER := 0;
  v_desc_consumos_clp     NUMBER := 0;
  v_desc_agencia_clp      NUMBER := 0;
  v_total_clp             NUMBER := 0;

BEGIN
  /* ------------------------------------------------------------
     Limpieza solicitada para re-ejecución segura:
     - tabla resultado
     - tabla errores
  -------------------------------------------------------------*/
  DELETE FROM detalle_diario_huespedes;
  DELETE FROM reg_errores;
  COMMIT;

  /* ------------------------------------------------------------
     Procesa huéspedes con salida = p_fecha_proceso
     salida = TRUNC(ingreso) + estadia
  -------------------------------------------------------------*/
  FOR r IN (
    SELECT rsv.id_huesped, rsv.id_reserva, rsv.estadia
      FROM reserva rsv
     WHERE TRUNC(rsv.ingreso) + rsv.estadia = TRUNC(p_fecha_proceso)
     ORDER BY rsv.id_huesped
  ) LOOP

    v_id_reserva := r.id_reserva;
    v_estadia    := r.estadia;

    /* Nombre huésped */
    SELECT h.appat_huesped || ' ' || h.apmat_huesped || ' ' || h.nom_huesped
      INTO v_nombre
      FROM huesped h
     WHERE h.id_huesped = r.id_huesped;

    /* Agencia (con control de errores y registro en REG_ERRORES) */
    v_agencia := fn_agencia_huesped(r.id_huesped);

    /* Consumos (USD) desde tabla TOTAL_CONSUMOS */
    v_consumos_usd := fn_consumos_huesped_usd(r.id_huesped);

    /* Tours (USD) desde package */
    v_tours_usd := pkg_cobranza_hotel.fn_monto_tours_usd(r.id_huesped);

    /* Número de personas (aprox.) */
    v_num_personas := fn_num_personas_huesped(r.id_huesped);

    /* ------------------------------------------------------------
       Valor por persona:
       - Regla: $35.000 CLP por persona (pero se calcula en USD)
       - USD = CLP / p_valor_dolar
       - Redondeo a entero en USD (según prerrequisito)
    -------------------------------------------------------------*/
    v_valor_personas_usd := ROUND((c_valor_persona_clp / p_valor_dolar) * v_num_personas, 0);

    /* ------------------------------------------------------------
       Alojamiento:
       - Diario: (valor_habitacion + valor_minibar)
       - Total: suma de habitaciones asociadas a la reserva * estadia
       Tablas:
       - DETALLE_RESERVA(id_reserva, id_habitacion)
       - HABITACION(id_habitacion, valor_habitacion, valor_minibar)
    -------------------------------------------------------------*/
    SELECT NVL(SUM((hb.valor_habitacion + hb.valor_minibar) * v_estadia), 0)
      INTO v_alojamiento_usd
      FROM detalle_reserva dr
      JOIN habitacion hb ON hb.id_habitacion = dr.id_habitacion
     WHERE dr.id_reserva = v_id_reserva;

    /* Subtotal (USD): alojamiento + consumos + tours + valor_personas */
    v_subtotal_usd := ROUND(v_alojamiento_usd + v_consumos_usd + v_tours_usd + v_valor_personas_usd, 0);

    /* Descuento consumos (por tramo) */
    v_pct_desc := fn_pct_desc_consumos(v_consumos_usd);
    v_desc_consumos_usd := ROUND(v_consumos_usd * v_pct_desc, 0);

    /* Descuento agencia:
       - SOLO si agencia = "Viajes Alberti" => 12% del acumulado
         (alojamiento + consumos + valor_personas) según enunciado
    */
    IF UPPER(TRIM(v_agencia)) = 'VIAJES ALBERTI' THEN
      v_desc_agencia_usd := ROUND((v_alojamiento_usd + v_consumos_usd + v_valor_personas_usd) * 0.12, 0);
    ELSE
      v_desc_agencia_usd := 0;
    END IF;

    /* Total (USD) */
    v_total_usd := ROUND(v_subtotal_usd - v_desc_consumos_usd - v_desc_agencia_usd, 0);

    /* ------------------------------------------------------------
       Conversión a CLP (enteros) para almacenar en DETALLE_DIARIO_HUESPEDES
       Regla: pesos = ROUND(usd * p_valor_dolar)
    -------------------------------------------------------------*/
    v_alojamiento_clp   := ROUND(v_alojamiento_usd * p_valor_dolar, 0);
    v_consumos_clp      := ROUND(v_consumos_usd * p_valor_dolar, 0);
    v_tours_clp         := ROUND(v_tours_usd * p_valor_dolar, 0);
    v_subtotal_clp      := ROUND(v_subtotal_usd * p_valor_dolar, 0);
    v_desc_consumos_clp := ROUND(v_desc_consumos_usd * p_valor_dolar, 0);
    v_desc_agencia_clp  := ROUND(v_desc_agencia_usd * p_valor_dolar, 0);
    v_total_clp         := ROUND(v_total_usd * p_valor_dolar, 0);

    /* Inserta resultado */
    INSERT INTO detalle_diario_huespedes(
      id_huesped, nombre, agencia,
      alojamiento, consumos, tours,
      subtotal_pago, descuento_consumos, descuentos_agencia, total
    ) VALUES (
      r.id_huesped, v_nombre, v_agencia,
      v_alojamiento_clp, v_consumos_clp, v_tours_clp,
      v_subtotal_clp, v_desc_consumos_clp, v_desc_agencia_clp, v_total_clp
    );

  END LOOP;

  COMMIT;

EXCEPTION
  WHEN OTHERS THEN
    DECLARE
      v_subprograma VARCHAR2(100);
      v_msg_error   VARCHAR2(300);
    BEGIN
      v_subprograma := 'SP_GENERAR_DETALLE_DIARIO_HUESPEDES - id_huesped=' || TO_CHAR(v_id_huesped);
      v_msg_error := SUBSTR(SQLERRM, 1, 300);
      
      INSERT INTO reg_errores (id_error, nomsubprograma, msg_error)
      VALUES (sq_error.NEXTVAL, v_subprograma, v_msg_error);
    EXCEPTION
      WHEN OTHERS THEN
        NULL; -- evitar fallo si ocurre otro error durante el registro del error
    END;
END;
/
SHOW ERRORS;


/* -------------------------------------------------------------------------
   PRUEBA CASO 2 (según enunciado)
   - Día actual para efectos del proceso: 18/08/2021
   - Tipo cambio USD->CLP: 915
---------------------------------------------------------------------------*/
BEGIN
  sp_generar_detalle_diario_huespedes(
    p_fecha_proceso => TO_DATE('18/08/2021','DD/MM/YYYY'),
    p_valor_dolar   => 915
  );
END;
/
-- Revisión resultados:
SELECT * FROM detalle_diario_huespedes ORDER BY id_huesped;
SELECT * FROM reg_errores ORDER BY id_error;
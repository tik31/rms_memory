// =============================================================================
// Тестбенч: tb_axis_to_axil_mem
// Описание:
//   Самопроверяющийся тестбенч для модуля axis_to_axil_mem.
//   Подаёт несколько пакетов данных по AXI-Stream с различными шаблонами,
//   проверяет корректность чтения через AXI4-Lite, а также тестирует
//   запись через AXI4-Lite.
//   Интервал между пакетами в симуляции намеренно сокращён (несколько
//   тактов вместо ~1 с реального времени).
//   Сообщения в Modelsim — на английском.
// =============================================================================

`timescale 1ns / 1ps

module tb_axis_to_axil_mem;

    // =========================================================================
    // Параметры тестбенча
    // =========================================================================
    localparam CLK_PERIOD  = 10;   // Период тактирования 100 МГц (нс)
    localparam MEM_DEPTH   = 32;   // Глубина памяти (слов)
    localparam INTER_BURST = 8;    // Пауза между порциями (тактов)
    localparam NUM_BURSTS  = 3;    // Количество тестовых порций

    // =========================================================================
    // Сигналы
    // =========================================================================
    reg        clk;
    reg        rst;

    // AXI-Stream
    reg [23:0] s_axis_tdata;
    reg [ 4:0] s_axis_tdest;
    reg        s_axis_tvalid;
    wire       s_axis_tready;

    // AXI4-Lite запись
    reg [31:0] s_axil_awaddr;
    reg        s_axil_awvalid;
    wire       s_axil_awready;
    reg [31:0] s_axil_wdata;
    reg [ 3:0] s_axil_wstrb;
    reg        s_axil_wvalid;
    wire       s_axil_wready;
    wire [ 1:0] s_axil_bresp;
    wire       s_axil_bvalid;
    reg        s_axil_bready;

    // AXI4-Lite чтение
    reg [31:0] s_axil_araddr;
    reg        s_axil_arvalid;
    wire       s_axil_arready;
    wire [31:0] s_axil_rdata;
    wire [ 1:0] s_axil_rresp;
    wire       s_axil_rvalid;
    reg        s_axil_rready;

    // =========================================================================
    // Счётчики ошибок
    // =========================================================================
    integer err_count;
    integer test_count;

    // =========================================================================
    // Экземпляр тестируемого модуля
    // =========================================================================
    axis_to_axil_mem #(
        .MEM_DEPTH(MEM_DEPTH)
    ) dut (
        .clk            (clk),
        .rst            (rst),

        .s_axis_tdata   (s_axis_tdata),
        .s_axis_tdest   (s_axis_tdest),
        .s_axis_tvalid  (s_axis_tvalid),
        .s_axis_tready  (s_axis_tready),

        .s_axil_awaddr  (s_axil_awaddr),
        .s_axil_awvalid (s_axil_awvalid),
        .s_axil_awready (s_axil_awready),
        .s_axil_wdata   (s_axil_wdata),
        .s_axil_wstrb   (s_axil_wstrb),
        .s_axil_wvalid  (s_axil_wvalid),
        .s_axil_wready  (s_axil_wready),
        .s_axil_bresp   (s_axil_bresp),
        .s_axil_bvalid  (s_axil_bvalid),
        .s_axil_bready  (s_axil_bready),

        .s_axil_araddr  (s_axil_araddr),
        .s_axil_arvalid (s_axil_arvalid),
        .s_axil_arready (s_axil_arready),
        .s_axil_rdata   (s_axil_rdata),
        .s_axil_rresp   (s_axil_rresp),
        .s_axil_rvalid  (s_axil_rvalid),
        .s_axil_rready  (s_axil_rready)
    );

    // =========================================================================
    // Генерация тактового сигнала
    // =========================================================================
    initial clk = 0;
    always #(CLK_PERIOD/2) clk = ~clk;

    // =========================================================================
    // Вспомогательные задачи
    // =========================================================================

    // Задача: ожидание нарастающего фронта CLK
    task clk_edge;
        @(posedge clk);
        #1; // небольшая задержка после фронта для корректной дельта-установки
    endtask

    // Задача: ожидание N тактов
    task wait_clk;
        input integer n;
        integer k;
        for (k = 0; k < n; k = k + 1)
            @(posedge clk);
        #1;
    endtask

    // Задача: выдача одной транзакции AXI-Stream (блокирующая — ждёт tready)
    task axis_send;
        input [23:0] data;
        input [ 4:0] dest;
        begin
            s_axis_tdata  = data;
            s_axis_tdest  = dest;
            s_axis_tvalid = 1'b1;
            // Ожидание подтверждения от ведомого
            @(posedge clk);
            while (!s_axis_tready) @(posedge clk);
            #1;
            s_axis_tvalid = 1'b0;
        end
    endtask

    // Задача: запись одного слова через AXI4-Lite.
    // RTL выдаёт awready и wready одновременно (однотактовый импульс).
    // Оба канала (AW и W) опрашиваются в одном цикле while, после чего
    // awvalid и wvalid снимаются совместно — это исключает ситуацию, когда
    // RTL успевает повторно захватить wdata с устаревшим значением.
    task axil_write;
        input [31:0] addr;
        input [31:0] data;
        input [ 3:0] strb;
        reg aw_done, w_done;
        begin
            aw_done = 1'b0;
            w_done  = 1'b0;
            @(posedge clk); #1;
            s_axil_awaddr  = addr;
            s_axil_awvalid = 1'b1;
            s_axil_wdata   = data;
            s_axil_wstrb   = strb;
            s_axil_wvalid  = 1'b1;

            // Опрашиваем оба канала одновременно; оба принимаются в одном такте
            while (!aw_done || !w_done) begin
                @(posedge clk);
                if (s_axil_awready) aw_done = 1'b1;
                if (s_axil_wready)  w_done  = 1'b1;
            end
            // Снимаем valid сразу после подтверждения
            #1;
            s_axil_awvalid = 1'b0;
            s_axil_wvalid  = 1'b0;

            // Ожидание bvalid
            s_axil_bready  = 1'b1;
            @(posedge clk);
            while (!s_axil_bvalid) @(posedge clk);
            #1;
            s_axil_bready  = 1'b0;
        end
    endtask

    // Задача: чтение одного слова через AXI4-Lite; результат в выходной переменной.
    // RTL выставляет rvalid одновременно с arready (однотактовый импульс).
    // rready держим в 0 до момента, когда rvalid уже видно, чтобы
    // избежать немедленного сброса rvalid раньше захвата данных.
    task axil_read;
        input  [31:0] addr;
        output [31:0] rdata;
        begin
            @(posedge clk); #1;
            s_axil_araddr  = addr;
            s_axil_arvalid = 1'b1;
            s_axil_rready  = 1'b0; // держим в 0, чтобы rvalid не исчез сразу

            // Ожидание arready; rvalid появляется в том же такте
            @(posedge clk);
            while (!s_axil_arready) @(posedge clk);
            #1;
            s_axil_arvalid = 1'b0;

            // rvalid уже = 1 (установлен RTL вместе с arready);
            // rready = 0, поэтому rvalid остаётся до явного квитирования
            if (!s_axil_rvalid) begin
                @(posedge clk);
                while (!s_axil_rvalid) @(posedge clk);
            end
            // Захват данных и квитирование rvalid через rready
            rdata = s_axil_rdata;
            #1;
            s_axil_rready = 1'b1;
            @(posedge clk); // один такт для завершения rvalid/rready-квитирования
            #1;
            s_axil_rready = 1'b0;
        end
    endtask

    // =========================================================================
    // Массивы ожидаемых значений
    // =========================================================================
    reg [31:0] expected [0:MEM_DEPTH-1];
    reg [31:0] got_data;

    // =========================================================================
    // Основной сценарий тестирования
    // =========================================================================
    integer burst_idx;
    integer word_idx;
    reg [23:0] tdata_val;
    reg [ 4:0] tdest_val;

    initial begin
        // --- Инициализация сигналов ---
        err_count      = 0;
        test_count     = 0;
        rst            = 1'b1;
        s_axis_tdata   = 24'd0;
        s_axis_tdest   =  5'd0;
        s_axis_tvalid  = 1'b0;
        s_axil_awaddr  = 32'd0;
        s_axil_awvalid = 1'b0;
        s_axil_wdata   = 32'd0;
        s_axil_wstrb   = 4'b1111;
        s_axil_wvalid  = 1'b0;
        s_axil_bready  = 1'b0;
        s_axil_araddr  = 32'd0;
        s_axil_arvalid = 1'b0;
        s_axil_rready  = 1'b0;

        // --- Снятие сброса ---
        repeat(5) @(posedge clk);
        #1;
        rst = 1'b0;
        repeat(2) @(posedge clk);
        #1;

        $display("========================================================");
        $display("TEST START: axis_to_axil_mem");
        $display("========================================================");

        // =====================================================================
        // Тест 1-3: Три различных шаблона AXI-Stream + чтение AXI-Lite
        // Шаблон 0: data = word_idx * 0x111 + burst*0x1000, dest = word_idx & 0x1F
        // Шаблон 1: data = ~(word_idx | burst<<8) & 0xFFFFFF, dest = (word_idx+5) & 0x1F
        // Шаблон 2: data = (burst*MEM_DEPTH + word_idx) * 0xAB, dest = (31-word_idx) & 0x1F
        // =====================================================================
        for (burst_idx = 0; burst_idx < NUM_BURSTS; burst_idx = burst_idx + 1) begin
            $display("--- Burst %0d: sending %0d words via AXI-Stream ---",
                     burst_idx, MEM_DEPTH);

            for (word_idx = 0; word_idx < MEM_DEPTH; word_idx = word_idx + 1) begin
                // Формирование шаблона данных в зависимости от номера порции
                case (burst_idx)
                    0: begin
                        tdata_val = (word_idx * 24'h111 + burst_idx * 24'h1000) & 24'hFFFFFF;
                        tdest_val = word_idx[4:0];
                    end
                    1: begin
                        tdata_val = ~(word_idx[23:0] | (burst_idx[23:0] << 8)) & 24'hFFFFFF;
                        tdest_val = ((word_idx + 5) & 5'h1F);
                    end
                    default: begin
                        tdata_val = ((burst_idx * MEM_DEPTH + word_idx) * 8'hAB) & 24'hFFFFFF;
                        tdest_val = (MEM_DEPTH - 1 - word_idx) & 5'h1F;
                    end
                endcase

                // Сохранение ожидаемого значения
                expected[word_idx] = {3'b000, tdest_val, tdata_val};
                // Отправка слова
                axis_send(tdata_val, tdest_val);
            end

            // Пауза между порциями (имитация реального интервала ~1с, сокращена)
            wait_clk(INTER_BURST);

            // --- Проверка через AXI4-Lite ---
            $display("--- Burst %0d: reading back via AXI4-Lite ---", burst_idx);
            for (word_idx = 0; word_idx < MEM_DEPTH; word_idx = word_idx + 1) begin
                axil_read(word_idx * 4, got_data);
                test_count = test_count + 1;
                if (got_data !== expected[word_idx]) begin
                    $error("FAIL [burst=%0d word=%0d]: expected=0x%08X got=0x%08X",
                           burst_idx, word_idx, expected[word_idx], got_data);
                    err_count = err_count + 1;
                end else begin
                    $display("  PASS [burst=%0d word=%02d]: 0x%08X",
                             burst_idx, word_idx, got_data);
                end
            end
        end

        // =====================================================================
        // Тест 4: Запись через AXI4-Lite и последующее чтение
        // =====================================================================
        $display("========================================================");
        $display("TEST: AXI4-Lite write and readback");
        $display("========================================================");

        begin : axil_write_test
            reg [31:0] wr_val;
            reg [31:0] rd_val;
            integer wi;
            for (wi = 0; wi < MEM_DEPTH; wi = wi + 1) begin
                wr_val = 32'hDEAD0000 | wi;
                axil_write(wi * 4, wr_val, 4'b1111);
                axil_read (wi * 4, rd_val);
                test_count = test_count + 1;
                if (rd_val !== wr_val) begin
                    $error("FAIL AXI-Lite WR [word=%0d]: wrote=0x%08X read=0x%08X",
                           wi, wr_val, rd_val);
                    err_count = err_count + 1;
                end else begin
                    $display("  PASS AXI-Lite WR [word=%02d]: 0x%08X", wi, rd_val);
                end
            end
        end

        // =====================================================================
        // Тест 5: Запись с неполными строб-сигналами (только старший байт)
        // =====================================================================
        $display("========================================================");
        $display("TEST: Partial write (WSTRB=0b1000, upper byte only)");
        $display("========================================================");

        begin : partial_strb_test
            reg [31:0] base_val;
            reg [31:0] exp_val;
            reg [31:0] rd_val;
            // Инициализируем слово 0 как 0x12345678
            axil_write(32'h00, 32'h12345678, 4'b1111);
            // Записываем только старший байт: 0xABxxxxxx
            axil_write(32'h00, 32'hABCDEFFF, 4'b1000);
            exp_val = 32'hAB345678; // только [31:24] изменён
            axil_read(32'h00, rd_val);
            test_count = test_count + 1;
            if (rd_val !== exp_val) begin
                $error("FAIL partial WSTRB: expected=0x%08X got=0x%08X", exp_val, rd_val);
                err_count = err_count + 1;
            end else begin
                $display("  PASS partial WSTRB: 0x%08X", rd_val);
            end
        end

        // =====================================================================
        // Тест 6: Переполнение счётчика — вторая порция из 32 слов
        //         перезаписывает первую (проверка адресации по модулю 32)
        // =====================================================================
        $display("========================================================");
        $display("TEST: Buffer wraparound (2nd burst overwrites 1st)");
        $display("========================================================");

        begin : wraparound_test
            reg [31:0] rd_val;
            integer wi2;

            // Первая порция: все слова = 0xAABBCC с dest=0x00
            for (wi2 = 0; wi2 < MEM_DEPTH; wi2 = wi2 + 1) begin
                axis_send(24'hAABBCC, 5'h00);
            end
            wait_clk(4);

            // Вторая порция: все слова = 0x112233 с dest=0x1F
            for (wi2 = 0; wi2 < MEM_DEPTH; wi2 = wi2 + 1) begin
                axis_send(24'h112233, 5'h1F);
            end
            wait_clk(4);

            // Ожидаем данные от второй порции
            for (wi2 = 0; wi2 < MEM_DEPTH; wi2 = wi2 + 1) begin
                axil_read(wi2 * 4, rd_val);
                test_count = test_count + 1;
                if (rd_val !== {3'b000, 5'h1F, 24'h112233}) begin
                    $error("FAIL wraparound [word=%0d]: expected=0x%08X got=0x%08X",
                           wi2, {3'b000, 5'h1F, 24'h112233}, rd_val);
                    err_count = err_count + 1;
                end
            end
            $display("  Wraparound test done.");
        end

        // =====================================================================
        // Итоговый результат
        // =====================================================================
        $display("========================================================");
        if (err_count == 0)
            $display("ALL TESTS PASSED: %0d checks, 0 errors.", test_count);
        else
            $display("TESTS FAILED: %0d errors out of %0d checks.", err_count, test_count);
        $display("========================================================");

        $finish;
    end

    // =========================================================================
    // Тайм-аут симуляции (защита от зависания)
    // =========================================================================
    initial begin
        #200000;
        $display("TIMEOUT: simulation did not finish in time.");
        $finish;
    end

endmodule

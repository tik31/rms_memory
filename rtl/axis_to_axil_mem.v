// =============================================================================
// Модуль: axis_to_axil_mem
// Описание:
//   IP-блок приёма данных по интерфейсу AXI-Stream с хранением во внутренней
//   памяти и предоставлением доступа к памяти через интерфейс AXI4-Lite.
//
//   Формат хранения одного 32-битного слова памяти:
//     [23:0]  = TDATA (24 бита входных данных)
//     [28:24] = TDEST (5 бит назначения канала)
//     [31:29] = 3'b000 (зарезервировано)
//
//   Размер буфера: 32 слова. Каждая новая порция из 32 слов перезаписывает
//   буфер. Счётчик слов работает непрерывно; TLAST игнорируется.
//
//   Выбор реализации памяти:
//     32 слова × 32 бита = 1024 бит.
//     Минимальный BRAM Xilinx 7 series = 36 Кбит — использование BRAM для
//     1 Кбит нецелесообразно (коэффициент использования ≈ 2,8%).
//     Принято решение: реализовать на регистрах (flip-flop).
//     При необходимости переноса на BRAM раскомментировать атрибут (* ram_style="block" *).
//
//   Частота: 100 МГц, единый домен тактирования.
//   Сброс: активный высокий синхронный.
// =============================================================================

`timescale 1ns / 1ps

module axis_to_axil_mem #(
    parameter MEM_DEPTH = 32  // Глубина буфера (слов)
) (
    // --- Системный интерфейс ---
    input  wire        clk,
    input  wire        rst,

    // --- AXI-Stream входной интерфейс ---
    input  wire [23:0] s_axis_tdata,
    input  wire [ 4:0] s_axis_tdest,
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    // s_axis_tlast намеренно не используется (по ТЗ)

    // --- AXI4-Lite ведомый интерфейс ---
    // Канал записи адреса
    input  wire [31:0] s_axil_awaddr,
    input  wire        s_axil_awvalid,
    output reg         s_axil_awready,

    // Канал записи данных
    input  wire [31:0] s_axil_wdata,
    input  wire [ 3:0] s_axil_wstrb,
    input  wire        s_axil_wvalid,
    output reg         s_axil_wready,

    // Канал ответа на запись
    output reg  [ 1:0] s_axil_bresp,
    output reg         s_axil_bvalid,
    input  wire        s_axil_bready,

    // Канал чтения адреса
    input  wire [31:0] s_axil_araddr,
    input  wire        s_axil_arvalid,
    output reg         s_axil_arready,

    // Канал чтения данных
    output reg  [31:0] s_axil_rdata,
    output reg  [ 1:0] s_axil_rresp,
    output reg         s_axil_rvalid,
    input  wire        s_axil_rready
);

    // =========================================================================
    // Внутренняя память (регистровая реализация)
    // Для принудительного вывода в BRAM заменить комментарий ниже:
    // (* ram_style = "block" *)
    // =========================================================================
    (* ram_style = "distributed" *)
    reg [31:0] mem [0:MEM_DEPTH-1];

    // =========================================================================
    // Блок приёма AXI-Stream
    // =========================================================================

    // Счётчик принятых слов в текущей порции (0..31)
    reg [4:0] rx_word_cnt;

    // Блок всегда готов принимать данные
    assign s_axis_tready = 1'b1;

    // Захват данных при наличии валидной транзакции
    wire axis_xfer = s_axis_tvalid & s_axis_tready;

    // =========================================================================
    // Блок AXI4-Lite: канал записи — сигналы управления
    // =========================================================================

    // Захваченный адрес и данные записи
    reg [31:0] wr_addr_latch;
    reg [31:0] wr_data_latch;
    reg [ 3:0] wr_strb_latch;

    // Флаг готовности адреса и данных записи
    reg wr_addr_valid;
    reg wr_data_valid;

    // Индекс слова памяти для записи (биты [6:2])
    wire [4:0] wr_mem_idx = wr_addr_latch[6:2];

    integer i;

    // =========================================================================
    // Объединённый блок записи в память.
    // ВСЕ записи в mem[] выполняются в одном always-блоке, чтобы избежать
    // ситуации нескольких драйверов (multi-driver) одного массива в симуляции.
    // Приоритет при коллизии адресов: AXI-Lite > AXI-Stream.
    // =========================================================================
    always @(posedge clk) begin
        if (rst) begin
            // Инициализация памяти и состояния приёма AXI-Stream
            rx_word_cnt   <= 5'd0;
            wr_addr_valid <= 1'b0;
            wr_data_valid <= 1'b0;
            wr_addr_latch <= 32'd0;
            wr_data_latch <= 32'd0;
            wr_strb_latch <= 4'd0;
            s_axil_awready <= 1'b0;
            s_axil_wready  <= 1'b0;
            s_axil_bvalid  <= 1'b0;
            s_axil_bresp   <= 2'b00;
            for (i = 0; i < MEM_DEPTH; i = i + 1)
                mem[i] <= 32'd0;
        end else begin
            // Значения по умолчанию для однотактовых импульсов
            s_axil_awready <= 1'b0;
            s_axil_wready  <= 1'b0;

            // --- Запись от AXI-Stream (в первую очередь — может быть перекрыта AXI-Lite) ---
            if (axis_xfer) begin
                mem[rx_word_cnt] <= {3'b000, s_axis_tdest, s_axis_tdata};
                if (rx_word_cnt == MEM_DEPTH - 1)
                    rx_word_cnt <= 5'd0;
                else
                    rx_word_cnt <= rx_word_cnt + 5'd1;
            end

            // --- Приём адреса записи AXI-Lite ---
            if (s_axil_awvalid && !wr_addr_valid) begin
                wr_addr_latch  <= s_axil_awaddr;
                wr_addr_valid  <= 1'b1;
                s_axil_awready <= 1'b1;
            end

            // --- Приём данных записи AXI-Lite ---
            if (s_axil_wvalid && !wr_data_valid) begin
                wr_data_latch <= s_axil_wdata;
                wr_strb_latch <= s_axil_wstrb;
                wr_data_valid <= 1'b1;
                s_axil_wready <= 1'b1;
            end

            // --- Выполнение записи AXI-Lite в память (перекрывает запись AXI-Stream) ---
            if (wr_addr_valid && wr_data_valid && !s_axil_bvalid) begin
                if (wr_strb_latch[0]) mem[wr_mem_idx][ 7: 0] <= wr_data_latch[ 7: 0];
                if (wr_strb_latch[1]) mem[wr_mem_idx][15: 8] <= wr_data_latch[15: 8];
                if (wr_strb_latch[2]) mem[wr_mem_idx][23:16] <= wr_data_latch[23:16];
                if (wr_strb_latch[3]) mem[wr_mem_idx][31:24] <= wr_data_latch[31:24];
                wr_addr_valid <= 1'b0;
                wr_data_valid <= 1'b0;
                s_axil_bvalid <= 1'b1;
                s_axil_bresp  <= 2'b00; // OKAY
            end

            // --- Квитирование ответа записи ---
            if (s_axil_bvalid && s_axil_bready)
                s_axil_bvalid <= 1'b0;
        end
    end

    // =========================================================================
    // Блок AXI4-Lite: канал чтения
    // =========================================================================

    // Индекс слова памяти для чтения (биты [6:2])
    wire [4:0] rd_mem_idx = s_axil_araddr[6:2];

    always @(posedge clk) begin
        if (rst) begin
            s_axil_arready <= 1'b0;
            s_axil_rvalid  <= 1'b0;
            s_axil_rdata   <= 32'd0;
            s_axil_rresp   <= 2'b00;
        end else begin
            s_axil_arready <= 1'b0;

            if (s_axil_arvalid && !s_axil_rvalid) begin
                // Приём адреса и немедленное чтение из памяти
                s_axil_arready <= 1'b1;
                s_axil_rdata   <= mem[rd_mem_idx];
                s_axil_rresp   <= 2'b00; // OKAY
                s_axil_rvalid  <= 1'b1;
            end

            // Квитирование ответа чтения
            if (s_axil_rvalid && s_axil_rready)
                s_axil_rvalid <= 1'b0;
        end
    end

endmodule
